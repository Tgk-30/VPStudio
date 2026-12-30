import Foundation
import Testing
@testable import VPStudio

@Suite("Native media bounded HTTP ranges", .serialized)
struct NativeMediaHTTPRangeReaderTests {
    typealias Reader = NativeMediaHTTPRangeReader

    @Test func oldLastModifiedCanPinARangeWithoutAnEntityTag() throws {
        let modified = "Tue, 15 Nov 1994 12:45:26 GMT"
        let response = try #require(HTTPURLResponse(url: URL(string: "https://1.1.1.1/movie")!, statusCode: 206,
            httpVersion: nil, headerFields: ["Last-Modified": modified, "Date": "Tue, 15 Nov 1994 12:46:26 GMT"]))
        #expect(NativeMediaRangeValidator.validated(response) == .lastModified(modified))
        #expect(NativeMediaRangeValidator.validated(response)?.ifRangeValue == modified)
    }

    @Test func weakEntityTagsAndRecentOrInvalidDatesRemainRejected() throws {
        let base = ["Last-Modified": "Tue, 15 Nov 1994 12:45:26 GMT", "Date": "Tue, 15 Nov 1994 12:46:26 GMT"]
        for fields in [base.merging(["ETag": "W/\"weak\""], uniquingKeysWith: { _, new in new }),
                       base.merging(["Date": "Tue, 15 Nov 1994 12:46:25 GMT"], uniquingKeysWith: { _, new in new }),
                       base.merging(["Date": "invalid"], uniquingKeysWith: { _, new in new }),
                       ["Last-Modified": base["Last-Modified"]!]] {
            let response = try #require(HTTPURLResponse(url: URL(string: "https://1.1.1.1/movie")!, statusCode: 206,
                httpVersion: nil, headerFields: fields))
            #expect(NativeMediaRangeValidator.validated(response) == nil)
        }
    }

    @Test func entityTagsRemainPreferredAndValidatorKindsCannotBeMixed() throws {
        let response = try #require(HTTPURLResponse(url: URL(string: "https://1.1.1.1/movie")!, statusCode: 206,
            httpVersion: nil, headerFields: ["ETag": "\"stable\"", "Last-Modified": "Tue, 15 Nov 1994 12:45:26 GMT",
                "Date": "Tue, 15 Nov 1994 12:46:26 GMT"]))
        #expect(NativeMediaRangeValidator.validated(response) == .entityTag("\"stable\""))
        #expect(NativeMediaRangeValidator.entityTag("value") != .lastModified("value"))
    }

    @Test func readsAndSeeksUseABoundedCacheAndAStableRepresentation() async throws {
        let trace = RangeRequestTrace()
        let reader = try makeReader(chunkBytes: 4) { request in
            trace.append(request)
            return try Self.reply(request, bytes: Data(0..<12))
        }
        try await onRangeWorker { () throws -> Void in
            #expect(try Self.read(reader, count: 2) == Data([0, 1]))
            #expect(try Self.read(reader, count: 8) == Data([2, 3]))
            #expect(try Self.read(reader, count: 4) == Data([4, 5, 6, 7]))
            #expect(try reader.seek(to: 1, relativeTo: SEEK_SET) == 1)
            #expect(try Self.read(reader, count: 3) == Data([1, 2, 3]))
            #expect(try reader.size() == 12)
            #expect(try reader.seek(to: 0, relativeTo: SEEK_END) == 12)
            #expect(try Self.read(reader, count: 1).isEmpty)
        }
        let requests = trace.requests
        #expect(requests.map { $0.value(forHTTPHeaderField: "Range") } == ["bytes=0-3", "bytes=4-7", "bytes=1-4"])
        #expect(requests.first?.value(forHTTPHeaderField: "If-Range") == nil)
        #expect(requests.dropFirst().allSatisfy { $0.value(forHTTPHeaderField: "If-Range") == "\"stable\"" })
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Accept-Encoding") == "identity" && !$0.httpShouldHandleCookies })
    }

    @Test func sizeProbePreservesAnAlreadyRequestedPositionAndClampsTheLastRange() async throws {
        let trace = RangeRequestTrace()
        let reader = try makeReader(chunkBytes: 4) { request in
            trace.append(request)
            return try Self.reply(request, bytes: Data(0..<7))
        }
        try await onRangeWorker { () throws -> Void in
            #expect(try reader.seek(to: 5, relativeTo: SEEK_SET) == 5)
            #expect(try reader.size() == 7)
            #expect(try Self.read(reader, count: 10) == Data([5, 6]))
            #expect(try Self.read(reader, count: 1).isEmpty)
        }
        #expect(trace.requests.map { $0.value(forHTTPHeaderField: "Range") } == ["bytes=0-3", "bytes=5-8"])
    }

    @Test func scopedMetadataBudgetCountsTransportRequestsButNotCachedReads() async throws {
        let trace = RangeRequestTrace()
        let reader = try makeReader(chunkBytes: 4, representationPin: .init()) { request in
            trace.append(request)
            return try Self.reply(request, bytes: Data(0..<24))
        }
        try await onRangeWorker { () throws -> Void in
            #expect(throws: Reader.MetadataBudgetError.exceeded) {
                try reader.withMetadataRequestBudget(2, seconds: 2) {
                    #expect(try Self.read(reader, count: 1) == Data([0]))
                    #expect(try reader.seek(to: 0, relativeTo: SEEK_SET) == 0)
                    #expect(try Self.read(reader, count: 1) == Data([0]))
                    #expect(try reader.seek(to: 12, relativeTo: SEEK_SET) == 12)
                    #expect(try Self.read(reader, count: 1) == Data([12]))
                    #expect(try reader.seek(to: 20, relativeTo: SEEK_SET) == 20)
                    _ = try Self.read(reader, count: 1)
                }
            }
            #expect(trace.requests.count == 2)
            // Exiting this scope doesn't poison an otherwise valid reader.
            #expect(try Self.read(reader, count: 1) == Data([20]))
        }
        #expect(trace.requests.map { $0.value(forHTTPHeaderField: "Range") } ==
            ["bytes=0-3", "bytes=12-15", "bytes=20-23"])
    }

    @Test(arguments: [0, 1])
    func metadataGatewayRetryCannotExtendTheRequestCountOrDeadline(retryAfter: Int) async throws {
        let trace = RangeRequestTrace()
        let reader = try makeReader(representationPin: .init()) { request in
            trace.append(request)
            let url = try #require(request.url)
            return (try #require(HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil,
                headerFields: ["Retry-After": String(retryAfter)])), Data())
        }
        try await onRangeWorker { () throws -> Void in
            if retryAfter == 0 {
                #expect(throws: Reader.MetadataBudgetError.exceeded) {
                    try reader.withMetadataRequestBudget(1, seconds: 2) { try Self.read(reader, count: 1) }
                }
            } else {
                #expect(throws: Reader.Failure.gatewayUnavailable(retryAfterSeconds: 1)) {
                    try reader.withMetadataRequestBudget(3, seconds: 0.8) { try Self.read(reader, count: 1) }
                }
            }
        }
        #expect(trace.requests.count == 1)
    }

    @Test func shorter206BodiesContinueAtTheirActualEndAndShareThePin() async throws {
        let trace = RangeRequestTrace(), pin = Reader.RepresentationPin()
        let first = try makeReader(chunkBytes: 8, representationPin: pin) { request in
            trace.append(request)
            return try Self.reply(request, bytes: Data(0..<20), limit: 3)
        }
        let second = try makeReader(chunkBytes: 8, representationPin: pin) { request in
            trace.append(request)
            return try Self.reply(request, bytes: Data(0..<20), limit: 3)
        }
        try await onRangeWorker {
            #expect(try Self.read(first, count: 8) == Data([0, 1, 2]))
            #expect(try Self.read(first, count: 8) == Data([3, 4, 5]))
            _ = try second.seek(to: 4, relativeTo: SEEK_SET)
            #expect(try Self.read(second, count: 2) == Data([4, 5]))
            _ = try second.seek(to: 16, relativeTo: SEEK_SET)
            #expect(try Self.read(second, count: 8) == Data([16, 17, 18]))
            #expect(try Self.read(second, count: 8) == Data([19]))
            #expect(try Self.read(second, count: 8).isEmpty)
        }
        #expect(trace.requests.map { $0.value(forHTTPHeaderField: "Range") } ==
            ["bytes=0-7", "bytes=3-10", "bytes=16-23", "bytes=19-26"])
        #expect(trace.requests.first?.value(forHTTPHeaderField: "If-Range") == nil)
        #expect(trace.requests.dropFirst().allSatisfy { $0.value(forHTTPHeaderField: "If-Range") == "\"stable\"" })
    }

    @Test(arguments: [false, true])
    func aShortAlignedPrefixCanRecoverTheSeekButNotChangeEntities(changed: Bool) async throws {
        let trace = RangeRequestTrace()
        let reader = try makeReader(chunkBytes: 8, representationPin: .init()) { request in
            trace.append(request)
            let ordinal = trace.requests.count
            return try Self.reply(request, bytes: Data(0..<30),
                                  tag: ordinal == 3 && changed ? "\"replacement\"" : "\"stable\"",
                                  limit: ordinal == 1 ? nil : 3)
        }
        try await onRangeWorker {
            #expect(try Self.read(reader, count: 1) == Data([0]))
            _ = try reader.seek(to: 14, relativeTo: SEEK_SET)
            if changed {
                #expect(throws: Reader.Failure.changedRepresentation) { try Self.read(reader, count: 4) }
            } else {
                #expect(try Self.read(reader, count: 4) == Data([14, 15]))
                #expect(try Self.read(reader, count: 4) == Data([16, 17, 18]))
            }
        }
        #expect(trace.requests.map { $0.value(forHTTPHeaderField: "Range") } ==
            (changed ? ["bytes=0-7", "bytes=8-15", "bytes=14-15"] : ["bytes=0-7", "bytes=8-15", "bytes=14-15", "bytes=16-23"]))
        #expect(trace.requests.dropFirst().allSatisfy { $0.value(forHTTPHeaderField: "If-Range") == "\"stable\"" })
    }

    @Test func exactOffsetRecoverySharesTheOriginalGatewayRetryBudget() async throws {
        let trace = RangeRequestTrace()
        let reader = try makeReader(chunkBytes: 8, representationPin: .init()) { request in
            trace.append(request)
            switch trace.requests.count {
            case 2, 4, 5:
                let url = try #require(request.url)
                return (try #require(HTTPURLResponse(url: url, statusCode: 503,
                    httpVersion: nil, headerFields: nil)), Data())
            default:
                return try Self.reply(request, bytes: Data(0..<30), limit: trace.requests.count == 1 ? nil : 3)
            }
        }
        try await onRangeWorker {
            #expect(try Self.read(reader, count: 1) == Data([0]))
            _ = try reader.seek(to: 14, relativeTo: SEEK_SET)
            do {
                _ = try Self.read(reader, count: 1)
                Issue.record("The shared retry budget was exceeded")
            } catch {
                #expect(NativeStreamDeliveryIssue.from(error) == .interrupted)
            }
        }
        #expect(trace.requests.map { $0.value(forHTTPHeaderField: "Range") } ==
            ["bytes=0-7", "bytes=8-15", "bytes=8-15", "bytes=14-15", "bytes=14-15"])
    }

    @Test func anAlignedReadCanDiscoverTheResourceEndsAtTheRequestedPosition() async throws {
        let trace = RangeRequestTrace()
        let reader = try makeReader(chunkBytes: 8, representationPin: .init()) { request in
            trace.append(request)
            return try Self.reply(request, bytes: Data(0..<4))
        }
        try await onRangeWorker {
            _ = try reader.seek(to: 4, relativeTo: SEEK_SET)
            #expect(try Self.read(reader, count: 1).isEmpty)
            #expect(try reader.size() == 4)
        }
        #expect(trace.requests.map { $0.value(forHTTPHeaderField: "Range") } == ["bytes=0-7"])
    }

    @Test(arguments: ["short", "dropped", "timeout", "busy"])
    func transientFailuresRetryTheSamePinnedRangeWithinOneDeadline(kind: String) async throws {
        let trace = RangeRequestTrace()
        let reader = try makeReader(representationPin: .init(), timeout: 5) { request in
            trace.append(request)
            let reply = try Self.reply(request, bytes: Data(0..<12))
            guard (2...3).contains(trace.requests.count) else { return reply }
            switch kind {
            case "short": return (reply.0, Data(reply.1.prefix(2)))
            case "dropped": throw URLError(.networkConnectionLost)
            case "timeout": throw URLError(.timedOut)
            default:
                let url = try #require(request.url)
                return (try #require(HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil,
                    headerFields: ["Retry-After": "1"])), Data())
            }
        }
        try await onRangeWorker { () throws -> Void in
            let first = try Self.read(reader, count: 4)
            let retried = try Self.read(reader, count: 4)
            let next = try Self.read(reader, count: 4)
            #expect(first == Data(0..<4))
            #expect(retried == Data(4..<8))
            #expect(next == Data(8..<12))
        }
        let requests = trace.requests, times = trace.instants
        try #require(requests.count == 5)
        #expect(requests[1...3].allSatisfy {
            $0.value(forHTTPHeaderField: "Range") == "bytes=4-7" && $0.value(forHTTPHeaderField: "If-Range") == "\"stable\""
        })
        for index in 1...2 {
            #expect(times[index].duration(to: times[index + 1]) >= .milliseconds(kind == "busy" ? 1000 : 90))
            #expect(requests[index + 1].timeoutInterval < requests[index].timeoutInterval)
        }
    }

    @Test func aRetryAfterAShortFirstBodyMustNotSpliceAChangedFile() async throws {
        let trace = RangeRequestTrace()
        let reader = try makeReader { request in
            trace.append(request)
            if trace.requests.count == 1 { return (try Self.reply(request, bytes: Data(0..<12)).0, Data([0])) }
            return try Self.reply(request, bytes: Data(0..<12), tag: "\"other\"")
        }
        try await onRangeWorker {
            #expect(throws: Reader.Failure.changedRepresentation) { try Self.read(reader, count: 4) }
        }
        #expect(trace.requests.count == 2)
    }

    @Test(arguments: [502, 503, 504], [nil, "0", "1"] as [String?])
    func aTransientGatewayFailureRetriesTheSamePinnedBytesOnce(status: Int, wait: String?) async throws {
        let trace = RangeRequestTrace()
        let reader = try makeReader(representationPin: .init()) { request in
            trace.append(request)
            if trace.requests.count == 2 {
                let url = try #require(request.url)
                let response = try #require(HTTPURLResponse(url: url, statusCode: status,
                    httpVersion: nil, headerFields: wait.map { ["Retry-After": $0] }))
                return (response, Data("not movie bytes".utf8))
            }
            return try Self.reply(request, bytes: Data(0..<12))
        }
        try await onRangeWorker { () throws -> Void in
            #expect(try Self.read(reader, count: 4) == Data([0, 1, 2, 3]))
            #expect(try Self.read(reader, count: 4) == Data([4, 5, 6, 7]))
            #expect(try Self.read(reader, count: 4) == Data([8, 9, 10, 11]))
        }
        #expect(trace.requests.map { $0.value(forHTTPHeaderField: "Range") } ==
            ["bytes=0-3", "bytes=4-7", "bytes=4-7", "bytes=8-11"])
        #expect(trace.requests.dropFirst().allSatisfy { $0.value(forHTTPHeaderField: "If-Range") == "\"stable\"" })
        if wait == "1" {
            let instants = trace.instants
            try #require(instants.count == 4)
            #expect(instants[1].duration(to: instants[2]) >= .seconds(1))
        }
    }

    @Test(arguments: [401, 403, 404, 410])
    func deniedPinnedLinkDoesNotRetryOrAcceptAnErrorBody(status: Int) async throws {
        let trace = RangeRequestTrace()
        let reader = try makeReader(representationPin: .init()) { request in
            trace.append(request)
            if trace.requests.count == 1 { return try Self.reply(request, bytes: Data(0..<12)) }
            let url = try #require(request.url)
            return (try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                headerFields: ["Retry-After": "0"])), Data("provider diagnostic not media".utf8))
        }
        try await onRangeWorker { () throws -> Void in
            #expect(try Self.read(reader, count: 4) == Data([0, 1, 2, 3]))
            #expect(throws: Reader.Failure.linkUnavailable) { try Self.read(reader, count: 4) }
            #expect(throws: Reader.Failure.linkUnavailable) { try Self.read(reader, count: 4) }
        }
        #expect(trace.requests.map { $0.value(forHTTPHeaderField: "Range") } == ["bytes=0-3", "bytes=4-7"])
        #expect(trace.requests.last?.value(forHTTPHeaderField: "If-Range") == "\"stable\"")
    }

    @Test func repeatedOverloadAndRetryAfterDoNotSpinOrRestartTheReader() async throws {
        for wait in [nil, "1", "2", "30", "Tue, 15 Nov 1994 12:45:26 GMT", "0.5", "+1", "0, 1", "１", ""] as [String?] {
            let trace = RangeRequestTrace()
            let reader = try makeReader { request in
                trace.append(request)
                let fields = wait.map { ["Retry-After": $0] }
                let url = try #require(request.url)
                return (try #require(HTTPURLResponse(url: url, statusCode: 503,
                    httpVersion: nil, headerFields: fields)), Data())
            }
            try await onRangeWorker { () throws -> Void in
                for _ in 0..<2 {
                    do {
                        _ = try Self.read(reader, count: 4)
                        Issue.record("An unavailable server unexpectedly returned bytes")
                    } catch {
                        #expect(NativeStreamDeliveryIssue.from(error) == .interrupted)
                    }
                }
            }
            #expect(trace.requests.count == (wait == nil || wait == "1" ? 3 : 1))
        }
    }

    @Test func theRetryDelayCannotExtendTheOriginalRangeDeadline() async throws {
        let trace = RangeRequestTrace()
        let reader = try makeReader(timeout: 0.7) { request in
            trace.append(request)
            return try Self.retryAfterOneSecond(request)
        }
        try await onRangeWorker {
            #expect(throws: Reader.Failure.gatewayUnavailable(retryAfterSeconds: 1)) {
                try Self.read(reader, count: 1)
            }
        }
        #expect(trace.requests.count == 1)
    }

    @Test func cancelDoesNotWaitForTheOriginRetryDelay() async throws {
        let trace = RangeRequestTrace()
        let receivedRequest = DispatchSemaphore(value: 0)
        let reader = try makeReader { request in
            trace.append(request)
            receivedRequest.signal()
            return try Self.retryAfterOneSecond(request)
        }
        defer { reader.cancel() }
        let pending = Task { try await onRangeWorker { try Self.read(reader, count: 1) } }
        let started = await onRangeWorkerNoThrow { receivedRequest.wait(timeout: .now() + 2) == .success }
        try #require(started)
        try await Task.sleep(for: .milliseconds(100))
        let cancelledAt = ContinuousClock.now
        reader.cancel()
        await #expect(throws: Reader.Failure.cancelled) { try await pending.value }
        #expect(cancelledAt.duration(to: .now) < .milliseconds(750))
        #expect(trace.requests.count == 1)
    }

    @Test func aGatewayRetryCannotAcceptAReplacementEntity() async throws {
        let trace = RangeRequestTrace()
        let reader = try makeReader(representationPin: .init()) { request in
            trace.append(request)
            if trace.requests.count == 2 {
                let url = try #require(request.url)
                return (try #require(HTTPURLResponse(url: url, statusCode: 502,
                    httpVersion: nil, headerFields: nil)), Data())
            }
            return try Self.reply(request, bytes: Data(0..<12),
                tag: trace.requests.count == 1 ? "\"stable\"" : "\"changed\"")
        }
        try await onRangeWorker { () throws -> Void in
            _ = try Self.read(reader, count: 4)
            #expect(throws: Reader.Failure.changedRepresentation) { try Self.read(reader, count: 4) }
            #expect(throws: Reader.Failure.changedRepresentation) { try Self.read(reader, count: 4) }
        }
        #expect(trace.requests.count == 3)
        #expect(trace.requests.last?.value(forHTTPHeaderField: "If-Range") == "\"stable\"")
    }

    @Test func invalidSeekCannotWrapOrPoisonSubsequentValidReads() async throws {
        let reader = try makeReader { try Self.reply($0, bytes: Data(0..<12)) }
        try await onRangeWorker { () throws -> Void in
            #expect(throws: Reader.Failure.invalidSeek) { try reader.seek(to: -1, relativeTo: SEEK_SET) }
            #expect(throws: Reader.Failure.invalidSeek) { try reader.seek(to: 0, relativeTo: 19) }
            #expect(try reader.size() == 12)
            #expect(throws: Reader.Failure.invalidSeek) { try reader.seek(to: Int64.max, relativeTo: SEEK_END) }
            #expect(throws: Reader.Failure.invalidSeek) { try reader.seek(to: 13, relativeTo: SEEK_SET) }
            #expect(try Self.read(reader, count: 1) == Data([0]))
        }
    }

    @Test func refusesUnboundedMalformedOrChangedResponses() async throws {
        let cases: [(Int, [String: String], Data, Reader.Failure)] = [
            (200, [:], Data(), .unsupportedRange),
            (416, [:], Data(), .unsupportedRange),
            (206, ["Content-Range": "bytes 1-3/12"], Data(), .invalidRange),
            (206, ["Content-Range": "bytes 0-3/*"], Data(), .invalidRange),
            (206, ["Content-Range": "bytes 0-3/9223372036854775808"], Data(), .invalidRange),
            (206, ["Content-Range": "bytes +0-3/12"], Data(), .invalidRange),
            (206, ["Content-Range": "bytes 0-2/12"], Data(), .truncatedResponse),
            (206, ["Content-Range": "bytes 0-4/12"], Data(), .invalidRange),
            (206, ["Content-Range": "bytes 0-2/12", "Content-Length": "4"], Data(), .invalidRange),
            (206, ["Content-Range": "bytes 0-3/12", "Content-Length": "5"], Data(), .invalidRange),
            (206, ["Content-Range": "bytes 0-3/12", "ETag": "W/\"weak\""], Data(), .missingValidator),
            (206, ["Content-Range": "bytes 0-3/12", "ETag": "unquoted"], Data(), .missingValidator),
            (206, ["Content-Range": "bytes 0-3/12", "Content-Encoding": "gzip"], Data(), .invalidResponse),
            (206, ["Content-Range": "bytes 0-3/12"], Data([0, 1]), .truncatedResponse),
            (206, ["Content-Range": "bytes 0-3/12"], Data([0, 1, 2, 3, 4]), .responseTooLarge),
        ]
        for (status, fields, data, failure) in cases {
            let reader = try makeReader(chunkBytes: 4) { request in
                let headers = ["ETag": "\"stable\""].merging(fields, uniquingKeysWith: { _, new in new })
                let url = try #require(request.url)
                return (try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)), data)
            }
            try await onRangeWorker { () throws -> Void in
                #expect(throws: failure) { try Self.read(reader, count: 4) }
                #expect(throws: failure) { try Self.read(reader, count: 4) }
            }
        }
    }

    @Test func missingStrongETagDoesNotPermitMixedMovieRanges() async throws {
        let reader = try makeReader(chunkBytes: 4) { request in
            let url = try #require(request.url)
            return (try #require(HTTPURLResponse(url: url, statusCode: 206, httpVersion: nil,
                                         headerFields: ["Content-Range": "bytes 0-3/12"])), Data([0, 1, 2, 3]))
        }
        try await onRangeWorker { () throws -> Void in #expect(throws: Reader.Failure.missingValidator) { try Self.read(reader, count: 4) } }
    }

    @Test func entityTagOrLengthChangesFailBeforeTheSecondBodyIsAccepted() async throws {
        for changeTag in [true, false] {
            let reader = try makeReader(chunkBytes: 4) { request in
                let second = request.value(forHTTPHeaderField: "If-Range") != nil
                return try Self.reply(request, bytes: Data(0..<(second && !changeTag ? 13 : 12)),
                                      tag: second && changeTag ? "\"new\"" : "\"stable\"")
            }
            try await onRangeWorker { () throws -> Void in
                _ = try Self.read(reader, count: 4)
                #expect(throws: Reader.Failure.changedRepresentation) { try Self.read(reader, count: 4) }
            }
        }
    }

    @Test func fullBodyAfterIfRangeOnlyProvesReplacementWithAComparableChangedValidator() async throws {
        let pin = ["ETag": "\"stable\""]
        let replacement = ["ETag": "\"new\""]
        let oldDate = "Tue, 15 Nov 1994 12:45:26 GMT"
        let modified = ["Last-Modified": oldDate, "Date": "Tue, 15 Nov 1994 12:48:26 GMT"]
        let updated = modified.merging(["Last-Modified": "Tue, 15 Nov 1994 12:46:26 GMT"]) { _, new in new }
        let cases: [([String: String], [String: String], Reader.Failure)] = [
            (pin, replacement, .changedRepresentation),
            (modified, updated, .changedRepresentation),
            (pin, pin, .unsupportedRange),
            (modified, modified, .unsupportedRange),
            (modified, replacement, .unsupportedRange),
            (pin, modified, .unsupportedRange),
            (pin, ["ETag": "W/\"new\""], .unsupportedRange),
            (pin, [:], .unsupportedRange),
            (pin, ["ETag": "\"new\"", "Content-Encoding": "gzip"], .unsupportedRange),
            (pin, ["ETag": "\"new\"", "Content-Range": "bytes 4-7/12"], .unsupportedRange),
        ]
        for (original, fullResponse, failure) in cases {
            let trace = RangeRequestTrace()
            let reader = try makeReader(chunkBytes: 4) { request in
                trace.append(request)
                let initial = request.value(forHTTPHeaderField: "If-Range") == nil
                let headers = initial
                    ? original.merging(["Content-Range": "bytes 0-3/12"]) { _, new in new }
                    : fullResponse.merging(["Content-Length": "12"]) { _, new in new }
                let url = try #require(request.url)
                let response = try #require(HTTPURLResponse(url: url, statusCode: initial ? 206 : 200,
                    httpVersion: nil, headerFields: headers))
                return (response, initial ? Data(0..<4) : Data(0..<12))
            }
            try await onRangeWorker { () throws -> Void in
                #expect(try Self.read(reader, count: 4) == Data(0..<4))
                #expect(throws: failure) { try Self.read(reader, count: 4) }
                #expect(throws: failure) { try Self.read(reader, count: 4) }
            }
            #expect(trace.requests.map { $0.value(forHTTPHeaderField: "Range") } == ["bytes=0-3", "bytes=4-7"])
            #expect(trace.requests.last?.value(forHTTPHeaderField: "If-Range") == (original["ETag"] ?? oldDate))
        }
    }

    @Test func finalURLCannotChangeEvenForAnotherPublicHost() async throws {
        let reader = try makeReader { _ in
            (try #require(HTTPURLResponse(url: URL(string: "https://1.1.1.1/changed")!, statusCode: 206, httpVersion: nil, headerFields: [:])), Data())
        }
        try await onRangeWorker { () throws -> Void in #expect(throws: Reader.Failure.blockedDestination) { try Self.read(reader, count: 1) } }
    }

    @Test func privateOriginsNeedTheExistingExplicitConfiguredServerCapability() async throws {
        let trace = RangeRequestTrace()
        let privateStream = Fixtures.stream(url: "http://127.0.0.1:45678/media", fileName: "movie.mkv")
        let configuration = URLProtocolHarness.makeSession { request in
            trace.append(request)
            return try Self.reply(request, bytes: Data(0..<4))
        }.configuration
        #expect(throws: Reader.Failure.invalidSource) { try Reader(stream: privateStream, configuration: configuration) }
        #expect(trace.requests.isEmpty)
        let approved = try Reader(stream: privateStream.markingTrustedConfiguredServerURL(), configuration: configuration)
        try await onRangeWorker { () throws -> Void in #expect(try Self.read(approved, count: 1) == Data([0])) }
        #expect(trace.requests.count == 1)
    }

    @Test @MainActor func closingDuringARangeReadReleasesOnlyAfterTheWorkerReturns() async throws {
        HangingNativeRangeProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HangingNativeRangeProtocol.self]
        let stream = Fixtures.stream(url: "https://93.184.216.34/media", fileName: "movie.mkv")
        let reader = try HeldDemuxRead(local: NativeMediaFileReader(url: NativeEngineFixtures.url("NativeStallVideo.mkv")),
                                       remote: Reader(stream: stream, configuration: configuration))
        let input = try await Task.detached { try NativeMediaInput(reader: reader) }.value
        let player = NativeEnginePlayer(muted: true)
        defer { reader.release.signal(); player.close() }
        reader.arm()
        await player.open(input)
        let started = await onRangeWorkerNoThrow { HangingNativeRangeProtocol.started.wait(timeout: .now() + 5) == .success }
        try #require(started)
        let start = ContinuousClock.now
        player.close()
        #expect(start.duration(to: .now) < .seconds(1))
        let cancelled = await onRangeWorkerNoThrow { reader.cancelled.wait(timeout: .now() + 2) == .success }
        try #require(cancelled)
        #expect(!input.hasReleasedContext)
        reader.release.signal()
        // Keep our own reference alive: teardown belongs to Close, not to
        // whichever observer happens to drop the last reference.
        #expect(await NativeEngineFixtures.wait(3) { input.hasReleasedContext })
    }

    @Test func cancellingAnOpenInterruptsItsBlockedRangeBeforeReplacement() async throws {
        HangingNativeRangeProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HangingNativeRangeProtocol.self]
        let stream = Fixtures.stream(url: "https://93.184.216.34/media", fileName: "movie.mp4")
        let opening = NativeEngineSource.openTask(stream, configuration: configuration)
        defer { opening.cancel() }
        let started = await onRangeWorkerNoThrow { HangingNativeRangeProtocol.started.wait(timeout: .now() + 5) == .success }
        try #require(started)
        let start = ContinuousClock.now
        opening.cancel()
        let result = await opening.result
        guard case .failure(let error) = result else { Issue.record("cancelled open returned a source"); return }
        #expect(error is CancellationError)
        #expect(start.duration(to: .now) < .seconds(1))
        // The open fails only after its request has completed
        // (didCompleteWithError). URLSession then calls the stub's
        // stopLoading on the protocol's own thread, with no ordering against
        // that delegate message: wait for that event, don't sample it.
        let stopped = await onRangeWorkerNoThrow { HangingNativeRangeProtocol.stopped.wait(timeout: .now() + 5) == .success }
        #expect(stopped)
    }

    @Test func cancellationIsTerminalAndWakesAnOutstandingRead() async throws {
        HangingNativeRangeProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HangingNativeRangeProtocol.self]
        let reader = try Reader(stream: Fixtures.stream(url: "https://93.184.216.34/media", fileName: "movie.mkv"), configuration: configuration)
        let read = Task { try await onRangeWorker { try Self.read(reader, count: 1) } }
        let started = await onRangeWorkerNoThrow { HangingNativeRangeProtocol.started.wait(timeout: .now() + 5) == .success }
        #expect(started)
        try await onRangeWorker { () throws -> Void in
            #expect(throws: Reader.Failure.concurrentAccess) { try Self.read(reader, count: 1) }
        }
        reader.cancel()
        await #expect(throws: Reader.Failure.cancelled) { try await read.value }
        try await onRangeWorker { () throws -> Void in #expect(throws: Reader.Failure.cancelled) { try reader.size() } }
    }

    @Test @MainActor func refusesBlockingRangeIOOnTheMainThread() throws {
        let reader = try makeReader { _ in throw URLProtocolHarnessError.missingHandler }
        #expect(throws: Reader.Failure.invalidExecutor) { try Self.read(reader, count: 1) }
    }

    @Test func aMissingBodyTimesOutAndLeavesTheReaderTerminal() async throws {
        HangingNativeRangeProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HangingNativeRangeProtocol.self]
        let reader = try Reader(stream: Fixtures.stream(url: "https://93.184.216.34/media", fileName: "movie.mkv"),
                                timeout: 0.05, configuration: configuration)
        try await onRangeWorker { () throws -> Void in
            let start = ProcessInfo.processInfo.systemUptime
            #expect(throws: Reader.Failure.timedOut) { try Self.read(reader, count: 1) }
            #expect(ProcessInfo.processInfo.systemUptime - start < 3)
            #expect(throws: Reader.Failure.timedOut) { try reader.size() }
        }
    }

    @Test func stoppedReaderNeverStartsANewRequestAndInvalidBudgetsAreRejected() async throws {
        let reader = try makeReader { _ in throw URLProtocolHarnessError.missingHandler }
        reader.cancel()
        try await onRangeWorker { () throws -> Void in #expect(throws: Reader.Failure.cancelled) { try Self.read(reader, count: 1) } }
        for bytes in [0, -1, Reader.maximumChunkBytes + 1] { #expect(throws: Reader.Failure.invalidSource) { try makeReader(chunkBytes: bytes) { _ in throw URLProtocolHarnessError.missingHandler } } }
        #expect(throws: Reader.Failure.invalidSource) { try Reader(stream: Fixtures.stream(url: "file:///movie.mkv", fileName: "movie.mkv")) }
    }

    @Test func sequentialSessionReadersRetainTheOriginalEntityTagAndLength() async throws {
        let pin = Reader.RepresentationPin(), trace = RangeRequestTrace()
        let first = try makeReader(representationPin: pin) { request in
            trace.append(request); return try Self.reply(request, bytes: Data(0..<12))
        }
        try await onRangeWorker { () throws -> Void in _ = try Self.read(first, count: 1) }
        first.cancel()
        let same = try makeReader(representationPin: pin) { request in
            trace.append(request); return try Self.reply(request, bytes: Data(0..<12))
        }
        try await onRangeWorker { () throws -> Void in
            #expect(try same.seek(to: 4, relativeTo: SEEK_SET) == 4)
            #expect(try Self.read(same, count: 1) == Data([4]))
        }
        same.cancel()
        #expect(trace.requests.map { $0.value(forHTTPHeaderField: "If-Range") } == [nil, "\"stable\""])
        for changedTag in [true, false] {
            let changed = try makeReader(representationPin: pin) { request in
                try Self.reply(request, bytes: Data(0..<(changedTag ? 12 : 13)), tag: changedTag ? "\"new\"" : "\"stable\"")
            }
            try await onRangeWorker { () throws -> Void in
                _ = try changed.seek(to: 8, relativeTo: SEEK_SET)
                #expect(throws: Reader.Failure.changedRepresentation) { try Self.read(changed, count: 1) }
            }
        }
    }

    @Test func validatedSourceBlocksAreReusedAcrossGenerationsAndBoundedToEightMiB() async throws {
        let pin = Reader.RepresentationPin(), trace = RangeRequestTrace(), block = 1_024 * 1_024
        let source = Data(repeating: 7, count: 11 * block)
        func reader() throws -> Reader {
            try makeReader(chunkBytes: block, representationPin: pin) { request in
                trace.append(request); return try Self.reply(request, bytes: source)
            }
        }
        let first = try reader()
        try await onRangeWorker { () throws -> Void in _ = try Self.read(first, count: 1) }
        first.cancel()
        let cached = try reader()
        try await onRangeWorker { () throws -> Void in #expect(try Self.read(cached, count: 1) == Data([7])) }
        cached.cancel()
        #expect(trace.requests.count == 1 && pin.cachedByteCount == block)
        for index in 1..<11 {
            let next = try reader()
            try await onRangeWorker { () throws -> Void in
                _ = try next.seek(to: Int64(index * block + 17), relativeTo: SEEK_SET)
                #expect(try Self.read(next, count: 1) == Data([7]))
            }
            next.cancel()
            #expect(pin.cachedByteCount <= 8 * block)
        }
        #expect(trace.requests.count == 11 && pin.cachedByteCount == 8 * block)
        let evicted = try reader()
        try await onRangeWorker { () throws -> Void in _ = try Self.read(evicted, count: 1) }
        evicted.cancel()
        #expect(trace.requests.count == 12 && trace.requests.last?.value(forHTTPHeaderField: "If-Range") == "\"stable\"")
        #expect(trace.requests.allSatisfy { request in
            let start = Int(request.value(forHTTPHeaderField: "Range")!.dropFirst(6).split(separator: "-")[0])!
            return start % block == 0
        })
        pin.removeCachedBytes()
        #expect(pin.cachedByteCount == 0)
    }

    @Test func reopeningAfterALargeIntervalReusesOnlyValidatedProbeBytes() async throws {
        let pin = Reader.RepresentationPin(), trace = RangeRequestTrace()
        let block = 1_024 * 1_024, probe = 32 * 1_024
        var bytes = Data()
        for index in 0..<32 { bytes.append(Data(repeating: UInt8(index), count: probe)) }
        bytes.append(Data(repeating: 87, count: 10 * block))
        let source = bytes
        let metadata = try makeReader(chunkBytes: probe, representationPin: pin) { request in
            trace.append(request); return try Self.reply(request, bytes: source)
        }
        let first = try makeReader(chunkBytes: block, initialReadAheadBytes: probe, representationPin: pin) { request in
            trace.append(request); return try Self.reply(request, bytes: source)
        }
        try await onRangeWorker {
            #expect(try Self.read(metadata, count: 1) == Data([0]))
            for index in 0..<32 {
                #expect(try Self.read(first, count: probe) == Data(repeating: UInt8(index), count: probe))
            }
            try first.setReadAhead(bytes: block)
            for index in 2..<11 {
                _ = try first.seek(to: Int64(index * block), relativeTo: SEEK_SET)
                #expect(try Self.read(first, count: 1) == Data([87]))
                #expect(pin.cachedByteCount <= 8 * block)
            }
        }
        metadata.cancel(); first.cancel()
        #expect(trace.requests.count == 32 + 9 && pin.cachedByteCount == 8 * block)

        let next = try makeReader(chunkBytes: block, initialReadAheadBytes: probe, representationPin: pin) { request in
            trace.append(request); return try Self.reply(request, bytes: source, tag: "\"replacement\"")
        }
        try await onRangeWorker {
            for index in 0..<32 {
                #expect(try Self.read(next, count: probe) == Data(repeating: UInt8(index), count: probe))
            }
            #expect(trace.requests.count == 32 + 9)
            try next.setReadAhead(bytes: block)
            #expect(throws: Reader.Failure.changedRepresentation) { try Self.read(next, count: 1) }
        }
        #expect(trace.requests.count == 32 + 10)
        #expect(trace.requests.last?.value(forHTTPHeaderField: "Range") == "bytes=1048576-2097151")
        #expect(trace.requests.last?.value(forHTTPHeaderField: "If-Range") == "\"stable\"")
        pin.removeCachedBytes()
        #expect(pin.cachedByteCount == 0)
    }

    /// A film of 60 Mbit/s: its first pictures lie across 4 MB, and every piece of the bridge opens it again.
    @Test func openingAHeavyFilmAsksForLongerPiecesOnceItReadsOn() async throws {
        let pin = Reader.RepresentationPin(), trace = RangeRequestTrace()
        let block = 1_024 * 1_024, probe = 32 * 1_024
        let source = Data((0..<(12 * block)).map { UInt8(truncatingIfNeeded: $0 / probe) })
        func ranges() -> [(start: Int, count: Int)] {
            trace.requests.compactMap { request in
                let ends = (request.value(forHTTPHeaderField: "Range") ?? "").dropFirst(6).split(separator: "-").compactMap { Int($0) }
                return ends.count == 2 ? (ends[0], ends[1] - ends[0] + 1) : nil
            }
        }
        let reader = try makeReader(chunkBytes: block, initialReadAheadBytes: probe, representationPin: pin) { request in
            trace.append(request); return try Self.reply(request, bytes: source)
        }
        try await onRangeWorker {
            for index in 0..<(5 * block / probe) {
                #expect(try Self.read(reader, count: probe) == Data(repeating: UInt8(truncatingIfNeeded: index), count: probe))
            }
            let opening = ranges()
            #expect(opening.prefix(32).allSatisfy { $0.count == probe }, "the first megabyte stays in small pieces the pin keeps")
            #expect(opening.count <= 32 + 9, "\(opening.count) requests for 5 MB")
            #expect(zip(opening, opening.dropFirst()).allSatisfy { $0.start + $0.count == $1.start }, "nothing twice, nothing left out")
            // A jump begins small again, and a second one does not inherit the first one's size.
            for place in [9 * block + 5, 7 * block + 9] {
                _ = try reader.seek(to: Int64(place), relativeTo: SEEK_SET)
                #expect(try Self.read(reader, count: probe).first == source[place])
                #expect(ranges().last.map { $0.start == place && $0.count == probe } == true)
            }
            #expect(pin.cachedByteCount <= 8 * block)
        }
        reader.cancel()
    }

    @Test func shortRepliesCannotReserveEveryCacheSlotAndClearingReleasesTheReserve() async throws {
        let pin = Reader.RepresentationPin(), trace = RangeRequestTrace()
        let source = Data((0..<512).map { UInt8(truncatingIfNeeded: $0) })
        for base in [0, 256] {
            let reader = try makeReader(chunkBytes: 64, initialReadAheadBytes: 16, representationPin: pin) { request in
                trace.append(request); return try Self.reply(request, bytes: source, limit: 1)
            }
            try await onRangeWorker {
                _ = try reader.seek(to: Int64(base), relativeTo: SEEK_SET)
                for index in 0..<130 {
                    #expect(try Self.read(reader, count: 16) == Data([UInt8(index)]))
                }
                #expect(pin.cachedByteCount == 128)
                let before = trace.requests.count
                _ = try reader.seek(to: Int64(base), relativeTo: SEEK_SET)
                for index in 0..<32 { #expect(try Self.read(reader, count: 16) == Data([UInt8(index)])) }
                #expect(trace.requests.count == before)
                #expect(try Self.read(reader, count: 16) == Data([32]))
                #expect(trace.requests.count == before + 1)
            }
            reader.cancel()
            pin.removeCachedBytes()
        }
    }

    @Test func distantProbesAndSequentialReadsKeepTheNormalEvictionOrder() async throws {
        let block = 1_024 * 1_024
        let source = Data(repeating: 13, count: block + 8_192)
        for start in [0, block - 8, block] {
            let pin = Reader.RepresentationPin(), trace = RangeRequestTrace()
            let reader = try makeReader(chunkBytes: 64, initialReadAheadBytes: 16, representationPin: pin) { request in
                trace.append(request); return try Self.reply(request, bytes: source)
            }
            try await onRangeWorker {
                if start == 0 { try reader.setReadAhead(bytes: 16) }
                _ = try reader.seek(to: Int64(start), relativeTo: SEEK_SET)
                for index in 0..<129 {
                    // Probes lie apart. Reading that goes on in one place asks for longer pieces past the first megabyte.
                    if start > 0 { _ = try reader.seek(to: Int64(start + index * 32), relativeTo: SEEK_SET) }
                    _ = try Self.read(reader, count: 16)
                }
                #expect(pin.cachedByteCount == 128 * 16)
                _ = try reader.seek(to: Int64(start), relativeTo: SEEK_SET)
                #expect(try Self.read(reader, count: 16) == Data(repeating: 13, count: 16))
                #expect(trace.requests.count == 130)
            }
            reader.cancel()
        }
    }

    @Test func simultaneousReadersCoalesceTheFirstBodyAndInheritItsRepresentation() async throws {
        let pin = Reader.RepresentationPin(), trace = RangeRequestTrace()
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let first = try makeReader(representationPin: pin) { request in
            trace.append(request); entered.signal()
            _ = release.wait(timeout: .now() + 3)
            return try Self.reply(request, bytes: Data(0..<12))
        }
        let second = try makeReader(representationPin: pin) { request in
            trace.append(request)
            return try Self.reply(request, bytes: Data(0..<12))
        }
        let active = Task { try await onRangeWorker { try Self.read(first, count: 1) } }
        let started = await onRangeWorkerNoThrow { entered.wait(timeout: .now() + 3) == .success }
        try #require(started)
        let queued = Task { try await onRangeWorker {
            let bytes = try Self.read(second, count: 1)
            #expect(try second.size() == 12, "A coalesced body must also install the pinned representation")
            return bytes
        } }
        try await waitForRangeReaders(pin, count: 1)
        #expect(trace.requests.count == 1)
        release.signal()
        #expect(try await active.value == Data([0]))
        #expect(try await queued.value == Data([0]))
        #expect(trace.requests.count == 1 && !pin.requestSnapshot.active && pin.requestSnapshot.waiting == 0)
    }

    @Test func cancellingAReaderWaitingForThePinDoesNotAbortTheActiveBody() async throws {
        let pin = Reader.RepresentationPin(), trace = RangeRequestTrace()
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let first = try makeReader(representationPin: pin) { request in
            trace.append(request); entered.signal()
            _ = release.wait(timeout: .now() + 3)
            return try Self.reply(request, bytes: Data(0..<12))
        }
        let second = try makeReader(representationPin: pin) { request in
            trace.append(request)
            return try Self.reply(request, bytes: Data(0..<12))
        }
        let active = Task { try await onRangeWorker { try Self.read(first, count: 1) } }
        let started = await onRangeWorkerNoThrow { entered.wait(timeout: .now() + 3) == .success }
        try #require(started)
        let queued = Task { try await onRangeWorker {
            _ = try second.seek(to: 4, relativeTo: SEEK_SET)
            return try Self.read(second, count: 1)
        } }
        try await waitForRangeReaders(pin, count: 1)
        second.cancel()
        await #expect(throws: Reader.Failure.cancelled) { try await queued.value }
        #expect(trace.requests.count == 1 && pin.requestSnapshot.active && pin.requestSnapshot.waiting == 0)
        release.signal()
        #expect(try await active.value == Data([0]))
        let third = try makeReader(representationPin: pin) { request in
            trace.append(request)
            return try Self.reply(request, bytes: Data(0..<12))
        }
        try await onRangeWorker {
            _ = try third.seek(to: 4, relativeTo: SEEK_SET)
            #expect(try Self.read(third, count: 1) == Data([4]))
        }
        #expect(trace.requests.count == 2 && trace.requests.last?.value(forHTTPHeaderField: "If-Range") == "\"stable\"")
    }

    @Test func actualPinnedReadersPrioritizeDemandAheadOfSpeculation() async throws {
        let pin = Reader.RepresentationPin(), trace = RangeRequestTrace()
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let first = try makeReader(representationPin: pin) { request in
            trace.append(request); entered.signal()
            _ = release.wait(timeout: .now() + 3)
            return try Self.reply(request, bytes: Data(0..<12))
        }
        let ahead = try makeReader(representationPin: pin) { request in
            trace.append(request); return try Self.reply(request, bytes: Data(0..<12))
        }
        let demand = try makeReader(representationPin: pin) { request in
            trace.append(request); return try Self.reply(request, bytes: Data(0..<12))
        }
        let active = Task { try await onRangeWorker { try Self.read(first, count: 1) } }
        let started = await onRangeWorkerNoThrow { entered.wait(timeout: .now() + 3) == .success }
        try #require(started)
        let future = Task { try await onRangeWorker {
            try ahead.setRequestPriority(.lookahead)
            _ = try ahead.seek(to: 4, relativeTo: SEEK_SET)
            return try Self.read(ahead, count: 1)
        } }
        try await waitForRangeReaders(pin, count: 1)
        let needed = Task { try await onRangeWorker {
            _ = try demand.seek(to: 8, relativeTo: SEEK_SET)
            return try Self.read(demand, count: 1)
        } }
        try await waitForRangeReaders(pin, count: 2)
        #expect(trace.requests.count == 1)
        release.signal()
        #expect(try await active.value == Data([0]))
        #expect(try await needed.value == Data([8]))
        #expect(try await future.value == Data([4]))
        #expect(trace.requests.map { $0.value(forHTTPHeaderField: "Range") } == ["bytes=0-3", "bytes=8-11", "bytes=4-7"])
    }

    @Test(arguments: [false, true]) func actualQueuedReaderUsesLivePromotionOrExplicitOverride(explicit: Bool) async throws {
        let pin = Reader.RepresentationPin(), trace = RangeRequestTrace()
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let priority = NativeVideoGenerationPriority(speculative: true)
        defer { release.signal() }
        let first = try makeReader(representationPin: pin) { request in
            trace.append(request); entered.signal(); _ = release.wait(timeout: .now() + 3)
            return try Self.reply(request, bytes: Data(0..<16))
        }
        let ahead = try makeReader(representationPin: pin) { request in trace.append(request); return try Self.reply(request, bytes: Data(0..<16)) }
        let promoted = try makeReader(representationPin: pin) { request in trace.append(request); return try Self.reply(request, bytes: Data(0..<16)) }
        let needed = try makeReader(representationPin: pin) { request in trace.append(request); return try Self.reply(request, bytes: Data(0..<16)) }
        let active = Task { try await onRangeWorker { try Self.read(first, count: 1) } }
        try #require(await onRangeWorkerNoThrow { entered.wait(timeout: .now() + 3) == .success })
        let future = Task { try await onRangeWorker {
            try ahead.setRequestPriority(.lookahead); _ = try ahead.seek(to: 4, relativeTo: SEEK_SET)
            return try Self.read(ahead, count: 1)
        } }
        try await waitForRangeReaders(pin, count: 1)
        let promotion = Task { try await onRangeWorker {
            try promoted.setRequestPriorityProvider { priority.isSpeculative ? .lookahead : .demand }
            if explicit { try promoted.setRequestPriority(.demand) }
            _ = try promoted.seek(to: 8, relativeTo: SEEK_SET)
            return try Self.read(promoted, count: 1)
        } }
        try await waitForRangeReaders(pin, count: 2)
        let demand = Task { try await onRangeWorker {
            _ = try needed.seek(to: 12, relativeTo: SEEK_SET)
            return try Self.read(needed, count: 1)
        } }
        try await waitForRangeReaders(pin, count: 3)
        if !explicit { priority.promote() }
        release.signal()
        #expect(try await active.value == Data([0]))
        #expect(try await promotion.value == Data([8]))
        #expect(try await demand.value == Data([12]))
        #expect(try await future.value == Data([4]))
        #expect(trace.requests.map { $0.value(forHTTPHeaderField: "Range") } == ["bytes=0-3", "bytes=8-11", "bytes=12-15", "bytes=4-7"])
        #expect(!pin.requestSnapshot.active && pin.requestSnapshot.waiting == 0)
    }

    @Test func priorityConfigurationDoesNotStartIOAndTerminalReadersRejectProviders() async throws {
        let trace = RangeRequestTrace(), reader = try makeReader { request in
            trace.append(request); return try Self.reply(request, bytes: Data(0..<8))
        }
        try await onRangeWorker {
            try reader.setRequestPriorityProvider { .lookahead }
            try reader.setRequestPriority(.demand)
            #expect(trace.requests.isEmpty)
            #expect(try Self.read(reader, count: 1) == Data([0]))
        }
        #expect(trace.requests.count == 1)
        reader.cancel()
        await #expect(throws: Reader.Failure.cancelled) {
            try await onRangeWorker { try reader.setRequestPriorityProvider { .demand } }
        }
    }

    @MainActor @Test func priorityProviderCannotConfigureOrPerformBlockingIOOnMain() throws {
        let reader = try makeReader { request in try Self.reply(request, bytes: Data(0..<8)) }
        #expect(throws: Reader.Failure.invalidExecutor) { try reader.setRequestPriorityProvider { .demand } }
    }

    @Test func gateWaitingConsumesTheExistingRequestTimeoutInsteadOfExtendingIt() async throws {
        let pin = Reader.RepresentationPin(), trace = RangeRequestTrace()
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let first = try makeReader(representationPin: pin) { request in
            trace.append(request); entered.signal()
            _ = release.wait(timeout: .now() + 3)
            return try Self.reply(request, bytes: Data(0..<12))
        }
        let second = try makeReader(representationPin: pin, timeout: 0.3) { request in
            trace.append(request); return try Self.reply(request, bytes: Data(0..<12))
        }
        let active = Task { try await onRangeWorker { try Self.read(first, count: 1) } }
        let started = await onRangeWorkerNoThrow { entered.wait(timeout: .now() + 3) == .success }
        try #require(started)
        let queued = Task { try await onRangeWorker {
            _ = try second.seek(to: 4, relativeTo: SEEK_SET)
            return try Self.read(second, count: 1)
        } }
        try await waitForRangeReaders(pin, count: 1)
        try await Task.sleep(for: .milliseconds(80))
        release.signal()
        _ = try await active.value
        #expect(try await queued.value == Data([4]))
        let request = try #require(trace.requests.last)
        #expect(request.timeoutInterval > 0 && request.timeoutInterval < 0.25)
    }

    private func makeReader(chunkBytes: Int = 4, initialReadAheadBytes: Int? = nil,
                            representationPin: Reader.RepresentationPin? = nil, timeout: TimeInterval = 30,
                            handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) throws -> Reader {
        let session = URLProtocolHarness.makeSession(handler: handler)
        defer { session.invalidateAndCancel() }
        return try Reader(stream: Fixtures.stream(url: "https://93.184.216.34/media", fileName: "movie.mkv"),
                          chunkBytes: chunkBytes, initialReadAheadBytes: initialReadAheadBytes, timeout: timeout,
                          configuration: session.configuration, representationPin: representationPin)
    }

    private static func read(_ reader: Reader, count: Int) throws -> Data {
        var buffer = [UInt8](repeating: 0, count: count)
        let amount = try buffer.withUnsafeMutableBufferPointer { try reader.read(into: $0.baseAddress!, count: count) }
        return Data(buffer.prefix(amount))
    }

    private static func retryAfterOneSecond(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        return (try #require(HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil,
            headerFields: ["Retry-After": "1"])), Data())
    }

    private static func reply(_ request: URLRequest, bytes: Data, tag: String = "\"stable\"",
                              limit: Int? = nil) throws -> (HTTPURLResponse, Data) {
        let raw = try #require(request.value(forHTTPHeaderField: "Range"))
        let range = raw.dropFirst(6).split(separator: "-").compactMap { Int($0) }
        let start = range[0], requestedEnd = min(range[1], bytes.count - 1)
        let end = limit.map { min(requestedEnd, start + $0 - 1) } ?? requestedEnd
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(url: url, statusCode: 206, httpVersion: nil,
                                                   headerFields: ["Content-Range": "bytes \(start)-\(end)/\(bytes.count)", "ETag": tag]))
        return (response, bytes.subdata(in: start..<(end + 1)))
    }
}

private final class RangeRequestTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [(URLRequest, ContinuousClock.Instant)] = []
    var requests: [URLRequest] { lock.withLock { storage.map { $0.0 } } }
    var instants: [ContinuousClock.Instant] { lock.withLock { storage.map { $0.1 } } }
    func append(_ request: URLRequest) { lock.withLock { storage.append((request, .now)) } }
}

/// Probe a real file, then block the demuxer's next AVIO read inside the
/// range reader. Hold its cancellation unwind separately from the request.
private final class HeldDemuxRead: NativeMediaByteReader, @unchecked Sendable {
    let cancelled = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    private let local: NativeMediaFileReader
    private let remote: NativeMediaHTTPRangeReader
    private let lock = NSLock()
    private var armed = false

    init(local: NativeMediaFileReader, remote: NativeMediaHTTPRangeReader) {
        self.local = local
        self.remote = remote
    }

    func arm() { lock.withLock { armed = true } }
    func cancel() { remote.cancel(); local.cancel() }
    func size() throws -> Int64 { try local.size() }
    func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 { try local.seek(to: offset, relativeTo: origin) }
    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        guard lock.withLock({ armed }) else { return try local.read(into: buffer, count: count) }
        do {
            return try remote.read(into: buffer, count: count)
        } catch NativeMediaHTTPRangeReader.Failure.cancelled {
            cancelled.signal()
            _ = release.wait(timeout: .now() + 5)
            throw NativeMediaHTTPRangeReader.Failure.cancelled
        }
    }
}

private final class HangingNativeRangeProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var started = DispatchSemaphore(value: 0)
    nonisolated(unsafe) static var stopped = DispatchSemaphore(value: 0)
    static func reset() {
        started = DispatchSemaphore(value: 0)
        stopped = DispatchSemaphore(value: 0)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.started.signal() }
    override func stopLoading() { Self.stopped.signal() }
}

private func onRangeWorker<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result(catching: body)) }
    }
}

private func onRangeWorkerNoThrow<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: body()) }
    }
}

private func waitForRangeReaders(_ pin: NativeMediaHTTPRangeReader.RepresentationPin, count: Int) async throws {
    let deadline = ContinuousClock.now + .seconds(2)
    while pin.requestSnapshot.waiting < count {
        guard ContinuousClock.now < deadline else { throw RangeGateTestTimeout() }
        try await Task.sleep(for: .milliseconds(5))
    }
}

private struct RangeGateTestTimeout: Error {}
