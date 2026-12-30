import Testing
import Foundation
@testable import VPStudio

// MARK: - Stub helper

private func makeRateLimitStubSession(
    handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)
) -> URLSession {
    URLProtocolHarness.makeSession(handler: handler)
}

// MARK: - Slot Queue Tests

@Suite("OpenSubtitlesService - Slot Queue", .serialized)
struct OpenSubtitlesSlotQueueTests {

    private let start = Date(timeIntervalSinceReferenceDate: 0)

    private actor Sleeps {
        var values: [UInt64] = []
        func record(_ nanoseconds: UInt64) { values.append(nanoseconds) }
    }

    private func sleeps(_ schedule: OpenSubtitlesRequestSchedule, after seconds: TimeInterval = 0) async throws -> [UInt64] {
        let log = Sleeps()
        try await schedule.waitForRequestSlot(now: start.addingTimeInterval(seconds)) { await log.record($0) }
        return await log.values
    }

    private func limited(_ value: String) -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: "https://example.invalid")!, statusCode: 429,
                        httpVersion: nil, headerFields: ["Retry-After": value])!
    }

    @Test func firstRequestIsNotDelayed() async throws {
        #expect(try await sleeps(OpenSubtitlesRequestSchedule()).isEmpty)
    }

    @Test func secondRapidRequestIsBlockedByMinimumInterval() async throws {
        var schedule = OpenSubtitlesRequestSchedule()
        schedule.recordSuccess(at: start)
        #expect(try await sleeps(schedule) == [150_000_000])
        #expect(try await sleeps(schedule, after: 0.1) == [50_000_000])
    }

    @Test func requestAfterIntervalPassesThrough() async throws {
        var schedule = OpenSubtitlesRequestSchedule()
        schedule.recordSuccess(at: start)
        #expect(try await sleeps(schedule, after: 0.15).isEmpty)
        #expect(try await sleeps(schedule, after: 0.2).isEmpty)
    }

    @Test func nextAllowedRequestDateDelaysBeyondMinimumInterval() async throws {
        var schedule = OpenSubtitlesRequestSchedule()
        schedule.recordRateLimit(limited("0.5"), at: start)
        #expect(try await sleeps(schedule) == [500_000_000])
        schedule.recordRateLimit(limited("3600"), at: start)
        #expect(try await sleeps(schedule) == [60_000_000_000])
    }

    @Test func slotQueueUsesLaterOfMinimumIntervalAndNextAllowedDate() async throws {
        var schedule = OpenSubtitlesRequestSchedule()
        schedule.recordRateLimit(limited("0.05"), at: start)
        #expect(try await sleeps(schedule) == [150_000_000])
        schedule.recordSuccess(at: start.addingTimeInterval(0.1))
        #expect(try await sleeps(schedule, after: 0.1) == [150_000_000])
        schedule.recordRateLimit(limited("0.5"), at: start.addingTimeInterval(0.1))
        #expect(try await sleeps(schedule, after: 0.1) == [500_000_000])
    }

    @Test func concurrentWaitsBeforeAnyResponseDoNotReserveSlots() async throws {
        let schedule = OpenSubtitlesRequestSchedule()
        async let a = sleeps(schedule)
        async let b = sleeps(schedule)
        async let c = sleeps(schedule)
        let waits = try await [a, b, c]
        #expect(waits == [[], [], []])
    }

    @Test func slotQueueRecoversAfterWaiting() async throws {
        var schedule = OpenSubtitlesRequestSchedule()
        schedule.recordSuccess(at: start)
        #expect(try await sleeps(schedule, after: 0.2).isEmpty)
        schedule.recordSuccess(at: start.addingTimeInterval(0.2))
        #expect(try await sleeps(schedule, after: 0.2) == [150_000_000])
        #expect(try await sleeps(schedule, after: 0.4).isEmpty)
    }
}

// MARK: - Retry-After Parsing Tests

@Suite("OpenSubtitlesService - Retry-After Parsing")
struct OpenSubtitlesRetryAfterParsingTests {

    @Test func retryAfterDelayParsesIntegerSeconds() {
        let response = HTTPURLResponse(
            url: URL(string: "https://api.opensubtitles.com")!,
            statusCode: 429,
            httpVersion: nil,
            headerFields: ["Retry-After": "5"]
        )!
        #expect(OpenSubtitlesRequestSchedule.retryAfterDelay(from: response) == 5.0)
    }

    @Test func retryAfterDelayParsesZeroSeconds() {
        let response = HTTPURLResponse(
            url: URL(string: "https://api.opensubtitles.com")!,
            statusCode: 429,
            httpVersion: nil,
            headerFields: ["Retry-After": "0"]
        )!
        #expect(OpenSubtitlesRequestSchedule.retryAfterDelay(from: response) == 0.0)
    }

    @Test func retryAfterDelayParsesFloatString() {
        let response = HTTPURLResponse(
            url: URL(string: "https://api.opensubtitles.com")!,
            statusCode: 429,
            httpVersion: nil,
            headerFields: ["Retry-After": "1.5"]
        )!
        #expect(OpenSubtitlesRequestSchedule.retryAfterDelay(from: response) == 1.5)
    }

    @Test func retryAfterDelayReturnsNilForMissingHeader() {
        let response = HTTPURLResponse(
            url: URL(string: "https://api.opensubtitles.com")!,
            statusCode: 429,
            httpVersion: nil,
            headerFields: [:]
        )!
        #expect(OpenSubtitlesRequestSchedule.retryAfterDelay(from: response) == nil)
    }

    @Test func retryAfterDelayReturnsNilForEmptyHeader() {
        let response = HTTPURLResponse(
            url: URL(string: "https://api.opensubtitles.com")!,
            statusCode: 429,
            httpVersion: nil,
            headerFields: ["Retry-After": ""]
        )!
        #expect(OpenSubtitlesRequestSchedule.retryAfterDelay(from: response) == nil)
    }

    @Test func retryAfterDelayReturnsNilForWhitespaceOnlyHeader() {
        let response = HTTPURLResponse(
            url: URL(string: "https://api.opensubtitles.com")!,
            statusCode: 429,
            httpVersion: nil,
            headerFields: ["Retry-After": "   "]
        )!
        #expect(OpenSubtitlesRequestSchedule.retryAfterDelay(from: response) == nil)
    }

    @Test func retryAfterDelayReturnsNilForNonNumericString() {
        let response = HTTPURLResponse(
            url: URL(string: "https://api.opensubtitles.com")!,
            statusCode: 429,
            httpVersion: nil,
            headerFields: ["Retry-After": "abc"]
        )!
        #expect(OpenSubtitlesRequestSchedule.retryAfterDelay(from: response) == nil)
    }

    @Test func retryAfterDelayReturnsNilForHTTPDateFormat() {
        let response = HTTPURLResponse(
            url: URL(string: "https://api.opensubtitles.com")!,
            statusCode: 429,
            httpVersion: nil,
            headerFields: ["Retry-After": "Wed, 21 Oct 2015 07:28:00 GMT"]
        )!
        // Current implementation does not parse HTTP-date format
        #expect(OpenSubtitlesRequestSchedule.retryAfterDelay(from: response) == nil)
    }

    @Test func retryAfterDelayClampsNegativeValueToZero() {
        let response = HTTPURLResponse(
            url: URL(string: "https://api.opensubtitles.com")!,
            statusCode: 429,
            httpVersion: nil,
            headerFields: ["Retry-After": "-10"]
        )!
        #expect(OpenSubtitlesRequestSchedule.retryAfterDelay(from: response) == 0.0)
    }

    @Test func retryAfterDelayTrimsWhitespace() {
        let response = HTTPURLResponse(
            url: URL(string: "https://api.opensubtitles.com")!,
            statusCode: 429,
            httpVersion: nil,
            headerFields: ["Retry-After": "  30  "]
        )!
        #expect(OpenSubtitlesRequestSchedule.retryAfterDelay(from: response) == 30.0)
    }

    @Test func retryAfterDelayReturnsNilForMalformedMixedString() {
        let response = HTTPURLResponse(
            url: URL(string: "https://api.opensubtitles.com")!,
            statusCode: 429,
            httpVersion: nil,
            headerFields: ["Retry-After": "10 seconds"]
        )!
        #expect(OpenSubtitlesRequestSchedule.retryAfterDelay(from: response) == nil)
    }

    @Test func retryAfterDelayPassesThroughLargeValueWithoutCapping() {
        let response = HTTPURLResponse(
            url: URL(string: "https://api.opensubtitles.com")!,
            statusCode: 429,
            httpVersion: nil,
            headerFields: ["Retry-After": "3600"]
        )!
        // Parsing preserves the header value; only an individual sleep is capped.
        #expect(OpenSubtitlesRequestSchedule.retryAfterDelay(from: response) == 3600.0)
    }
}

// MARK: - Service Integration Tests

@Suite("OpenSubtitlesService - Rate Limit Integration")
struct OpenSubtitlesRateLimitIntegrationTests {

    @Test func searchRateLimitsConsecutiveRequests() async throws {
        final class State: @unchecked Sendable {
            private let lock = NSLock()
            private var timestamps: [Date] = []
            func record() {
                lock.lock(); defer { lock.unlock() }
                timestamps.append(Date())
            }
            var all: [Date] {
                lock.lock(); defer { lock.unlock() }
                return timestamps
            }
        }
        let state = State()

        let session = makeRateLimitStubSession { request in
            state.record()
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"data":[]}"#.utf8))
        }

        let service = OpenSubtitlesService(apiKey: "key", session: session)

        _ = try await service.search(query: "A")
        _ = try await service.search(query: "B")

        let timestamps = state.all
        #expect(timestamps.count == 2)
        let interval = timestamps[1].timeIntervalSince(timestamps[0])
        #expect(interval >= 0.10, "Expected rate-limiting delay, got \(interval)s")
    }

    @Test func searchRetriesOnceAfter429WithRetryAfter() async throws {
        final class State: @unchecked Sendable {
            private let lock = NSLock()
            private var timestamps: [Date] = []
            private var count = 0
            func record() -> Int {
                lock.lock(); defer { lock.unlock() }
                count += 1
                timestamps.append(Date())
                return count
            }
            var all: [Date] {
                lock.lock(); defer { lock.unlock() }
                return timestamps
            }
        }
        let state = State()

        let session = makeRateLimitStubSession { request in
            let call = state.record()
            let url = request.url!
            if call == 1 {
                let headers = ["Retry-After": "0.3"]
                let response = HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: headers)!
                return (response, Data())
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"data":[]}"#.utf8))
        }

        let service = OpenSubtitlesService(apiKey: "key", session: session)
        _ = try await service.search(query: "Movie")

        #expect(state.all.count == 2)
        let delay = state.all[1].timeIntervalSince(state.all[0])
        #expect(delay >= 0.25, "Expected retry delay ~0.3s, got \(delay)s")
    }

    @Test func searchRetriesOnceAfter429WithoutRetryAfter() async throws {
        final class State: @unchecked Sendable {
            private let lock = NSLock()
            private var timestamps: [Date] = []
            private var count = 0
            func record() -> Int {
                lock.lock(); defer { lock.unlock() }
                count += 1
                timestamps.append(Date())
                return count
            }
            var all: [Date] {
                lock.lock(); defer { lock.unlock() }
                return timestamps
            }
        }
        let state = State()

        let session = makeRateLimitStubSession { request in
            let call = state.record()
            let url = request.url!
            if call == 1 {
                let response = HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: nil)!
                return (response, Data())
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"data":[]}"#.utf8))
        }

        let service = OpenSubtitlesService(apiKey: "key", session: session)
        _ = try await service.search(query: "Movie")

        #expect(state.all.count == 2)
        let delay = state.all[1].timeIntervalSince(state.all[0])
        #expect(delay >= 0.10, "Expected minimum interval delay, got \(delay)s")
    }

    @Test func searchThrowsAfterRepeated429Responses() async {
        final class State: @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0
            func record() -> Int {
                lock.lock(); defer { lock.unlock() }
                count += 1
                return count
            }
            var current: Int {
                lock.lock(); defer { lock.unlock() }
                return count
            }
        }
        let state = State()

        let session = makeRateLimitStubSession { request in
            _ = state.record()
            let response = HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }

        let service = OpenSubtitlesService(apiKey: "key", session: session)

        await #expect(throws: SubtitleError.self) {
            _ = try await service.search(query: "Movie")
        }
        #expect(state.current == 2)
    }

    @Test func rateLimitingSharedAcrossServiceMethods() async throws {
        final class State: @unchecked Sendable {
            private let lock = NSLock()
            private var timestamps: [Date] = []
            func record() {
                lock.lock(); defer { lock.unlock() }
                timestamps.append(Date())
            }
            var all: [Date] {
                lock.lock(); defer { lock.unlock() }
                return timestamps
            }
        }
        let state = State()

        let session = makeRateLimitStubSession { request in
            state.record()
            let url = request.url!
            if url.path.hasSuffix("/login") {
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data(#"{"token":"t"}"#.utf8))
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"data":[]}"#.utf8))
        }

        let service = OpenSubtitlesService(apiKey: "key", session: session)
        _ = try await service.search(query: "Movie")
        _ = try await service.login(username: "u", password: "p")

        let timestamps = state.all
        #expect(timestamps.count == 2)
        let interval = timestamps[1].timeIntervalSince(timestamps[0])
        #expect(interval >= 0.10, "Expected shared rate-limiting delay, got \(interval)s")
    }

    @Test func searchUsesMinimumIntervalWhenRetryAfterIsZero() async throws {
        final class State: @unchecked Sendable {
            private let lock = NSLock()
            private var timestamps: [Date] = []
            private var count = 0
            func record() -> Int {
                lock.lock(); defer { lock.unlock() }
                count += 1
                timestamps.append(Date())
                return count
            }
            var all: [Date] {
                lock.lock(); defer { lock.unlock() }
                return timestamps
            }
        }
        let state = State()

        let session = makeRateLimitStubSession { request in
            let call = state.record()
            let url = request.url!
            if call == 1 {
                let headers = ["Retry-After": "0"]
                let response = HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: headers)!
                return (response, Data())
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"data":[]}"#.utf8))
        }

        let service = OpenSubtitlesService(apiKey: "key", session: session)
        _ = try await service.search(query: "Movie")

        #expect(state.all.count == 2)
        let delay = state.all[1].timeIntervalSince(state.all[0])
        #expect(delay >= 0.10, "Expected minimum interval delay, got \(delay)s")
    }
}
