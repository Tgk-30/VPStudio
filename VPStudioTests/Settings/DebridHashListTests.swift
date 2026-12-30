import Foundation
import os
import SwiftUI
import Testing
import zlib
@testable import VPStudio

@Suite("Shared cloud lists", .serialized)
@MainActor
struct DebridHashListTests {
    typealias Entry = DebridHashList.Entry
    typealias Connection = DebridCloudTransferConnection
    private let a = String(repeating: "a", count: 40)
    private let b = String(repeating: "b", count: 40)
    private let c = String(repeating: "c", count: 40)
    private let d = String(repeating: "d", count: 40)

    @Test func readsTheMacEnvelopeAndRoundTripsOptionalLabels() async throws {
        let path = ProcessInfo.processInfo.environment["VPSTUDIO_CLOUD_LIST_MAC"]
        let fixture = try path.map { try String(contentsOfFile: $0, encoding: .utf8) }
            ?? "dshl1:eJyrVipTsjLUUcosSc0tVrKKrlbKULJSSiQSKOko5QGV--UXlWSkFuUp-GSmZ5QUKxzarvC0Z7pSrQ7EtCQiAcw0kCEKIUWJmXlKtbG1AN3GOPY"
        let received = try await DebridHashList.parse(" \n" + fixture + "\n")
        #expect(received.entries.map(\.id) == [a, b])
        #expect(received.entries.compactMap(\.name) == ["Northern Lights · 北", "Night Train"])
        let output = try await DebridHashList.encode(received.entries, includeNames: true)
        #expect(!output.contains("=") && !output.contains("/") && !output.contains("+"))
        let again = try await DebridHashList.parse(output)
        #expect(again.entries == received.entries)
        if let path = ProcessInfo.processInfo.environment["VPSTUDIO_CLOUD_LIST_SWIFT"] {
            try output.write(toFile: path, atomically: true, encoding: .utf8)
        }
        let privateCopy = try await DebridHashList.encode(received.entries, includeNames: false)
        let unnamed = try await DebridHashList.parse(privateCopy)
        #expect(unnamed.entries.compactMap(\.name).isEmpty)
        #expect(unnamed.entries.map(\.id) == [a, b])
    }

    @Test func rawHashesAreWholeTokensAndUnsupportedOrRepeatedItemsAreCounted() async throws {
        let list = try await DebridHashList.parse("\(a.uppercased()) \(a),\(b)\n\(c)123\nhttps://example.invalid/\(d)")
        #expect(list.entries.map(\.id) == [a, b])
        #expect(list.omitted == 3)
        #expect(Entry(hash: String(repeating: "a", count: 32)) == nil)
        #expect(Entry(hash: String(repeating: "1", count: 64)) == nil)
        #expect(Entry(hash: a, name: "https://example.invalid/secret")?.name == nil)
        #expect(Entry(hash: b, name: "Night\u{202E} train")?.name == "Night train")
        let mixed = try compressed(#"{"v":1,"items":[{"h":"\#(a)","n":"First"},null,{"h":false},{"h":"\#(a)"},{"h":"\#(b)","n":4}]}"#)
        let rows = try await DebridHashList.parse(mixed)
        #expect(rows.entries.map(\.id) == [a, b])
        #expect(rows.entries.compactMap(\.name) == ["First"])
        #expect(rows.omitted == 3)
    }

    @Test func rejectsDamageWrongVersionsAndAllThreeSizeLimits() async throws {
        for input in ["dshl1:!" + a, "dshl1:eJyrVipT", "dshl2:" + b, "",
                      try compressed(#"{"v":2,"items":[{"h":"\#(a)"}]}"#),
                      try compressed(#"{"v":1,"items":[{"h":"\#(a)"}]}"#, trailing: true)] {
            await #expect(throws: DebridHashList.Failure.self) { try await DebridHashList.parse(input) }
        }
        let inflated = try compressed(String(repeating: " ", count: 4 * 1024 * 1024 + 1))
        let items = try compressed(#"{"v":1,"items":["# + String(repeating: "null,", count: 10_000) + #"{"h":"\#(a)"}]}"#)
        for value in [inflated, items, "dshl1:" + String(repeating: "A", count: 256 * 1024 + 1)] {
            await #expect(throws: DebridHashList.Failure.tooLarge) { try await DebridHashList.parse(value) }
        }
    }

    @Test func filteredExportCannotRevealAnUnmatchedTransferOrCopyAcrossAccounts() async throws {
        let wire = Wire()
        let session = URLProtocolHarness.makeSession { try wire.respond($0) }
        defer { session.invalidateAndCancel() }
        let saved = try connection(session)
        let transfers = DebridCloudTransfersModel()
        await transfers.load(fromStart: true) { saved }
        transfers.applySearch("Lights")
        let scope = try #require(transfers.listScope())
        let model = DebridHashListModel(scope: scope)
        #expect(scope.isRefined && scope.loadedHashes == [a, b])
        model.showExport()
        #expect(model.entries.map(\.id) == [a])
        var output: String?
        await model.copy(connection: { saved }) { output = $0 }
        let list = try await DebridHashList.parse(try #require(output))
        #expect(list.entries.map(\.id) == [a] && list.entries.first?.name == nil)
        model.includeNames = true
        #expect(!model.copied)
        await model.copy(connection: { saved }) { output = $0 }
        let named = try await DebridHashList.parse(try #require(output))
        #expect(named.entries.first?.name == "Northern Lights")
        await model.copy(connection: { try connection(session, token: "rotated") }) { _ in Issue.record("Copied stale account") }
        #expect(!model.copied && model.notice != nil)
        model.back()
        await model.paste(b + "\n" + c)
        #expect(model.entries.map(\.id) == [c])
        #expect(model.omitted == 1)
        #expect(wire.requests == ["list"])
    }

    @Test func settingsCanFindListsAndOnlyTheActiveSelectionReachesSharing() async throws {
        for term in ["transfer lists", "hash list", "hashlist", "dshl1", "yawf import"] {
            #expect(SettingsDestination.debridCloud.matches(term))
        }
        let wire = Wire()
        let session = URLProtocolHarness.makeSession { try wire.respond($0) }
        defer { session.invalidateAndCancel() }
        let saved = try connection(session)
        let browser = DebridCloudTransfersModel()
        await browser.load(fromStart: true) { saved }
        browser.beginSelection()
        #expect(browser.listScope() == nil)
        let second = try #require(browser.visibleRows.last)
        browser.toggleSelection(for: second)
        let scope = try #require(browser.listScope())
        let share = DebridHashListModel(scope: scope)
        #expect(share.page == .share && share.entries.map(\.id) == [b])
        #expect(share.selection == [b] && share.includeNames == false)
        share.back()
        await share.paste(c)
        #expect(share.page == .share && share.selection == [b])
        share.invalidate()
        await share.copy(connection: { saved }) { _ in Issue.record("Revoked list copied") }
        #expect(browser.selectedTransferIDs == [second.id])
        browser.applySearch("Lights")
        #expect(!browser.canShareSelection && browser.listScope() == nil)
        #expect(wire.requests == ["list"])
    }

    @Test(arguments: [DebridServiceType.realDebrid, .torBox])
    func onlyTheConfirmedSelectionIsAddedWithoutAnUnlockOrAutoRetry(service: DebridServiceType) async throws {
        let wire = Wire(replies: [200, 400, 200])
        let session = URLProtocolHarness.makeSession { try wire.respond($0) }
        defer { session.invalidateAndCancel() }
        let saved = try connection(session, service: service)
        let model = emptyModel(saved)
        await model.paste([a, b, a, c, d].joined(separator: "\n"))
        #expect(model.omitted == 1)
        model.prepareApproval()
        let cancelled = try #require(model.approval)
        model.cancelApproval()
        model.toggle(model.entries[1])
        model.prepareApproval()
        let approval = try #require(model.approval)
        await model.submit(cancelled) { saved }
        #expect(wire.requests.isEmpty && !model.attemptedImport)
        #expect(approval.entries.map(\.id) == [a, c, d])
        await model.submit(approval) { saved }
        await model.submit(approval) { saved }
        #expect(wire.requests == [a, c, d])
        #expect(model.outcomes == [a: .added, c: .rejected, d: .added])
        #expect(model.page == .results && model.attemptedImport && !model.busy)
        model.back()
        await model.paste(a + " " + c + " " + d)
        #expect(model.entries.map(\.id) == [c])
    }

    @Test(arguments: [503, 429, 401, 307, 204])
    func ambiguousDeclinedAndRedirectedRepliesStopTheQueue(status: Int) async throws {
        let wire = Wire(replies: [status])
        let session = URLProtocolHarness.makeSession { try wire.respond($0) }
        defer { session.invalidateAndCancel() }
        let saved = try connection(session)
        let model = emptyModel(saved)
        await model.paste(a + " " + b)
        model.prepareApproval()
        let approval = try #require(model.approval)
        await model.submit(approval) { saved }
        #expect(wire.requests == [a])
        #expect(model.outcomes[a] == (status == 401 || status == 429 ? .rejected : .uncertain))
        #expect(model.outcomes[b] == nil)
        #expect(model.notice != nil && model.notice?.contains("private-error") == false)
    }

    @Test func torBoxMustConfirmTheAddEvenWithAnIdentifier() async throws {
        let wire = Wire(replies: [202])
        let session = URLProtocolHarness.makeSession { try wire.respond($0) }
        defer { session.invalidateAndCancel() }
        let saved = try connection(session, service: .torBox)
        let model = emptyModel(saved)
        await model.paste(a + " " + c)
        model.prepareApproval()
        await model.submit(try #require(model.approval)) { saved }
        #expect(wire.requests == [a])
        #expect(model.outcomes == [a: .uncertain])
    }

    @Test(arguments: ["rotate", "stop", "leave"])
    func theNextAddRequiresTheSameAccountAndAnActiveReview(event: String) async throws {
        let wire = Wire(replies: [200])
        let session = URLProtocolHarness.makeSession { try wire.respond($0) }
        defer { session.invalidateAndCancel() }
        let saved = try connection(session)
        let model = emptyModel(saved)
        await model.paste(a + " " + b)
        model.prepareApproval()
        let approval = try #require(model.approval)
        var reads = 0
        await model.submit(approval) {
            reads += 1
            if reads == 2 {
                switch event {
                case "stop": model.stopAfterCurrent()
                case "leave": model.invalidate()
                default: return try connection(session, token: "rotated")
                }
            }
            return saved
        }
        #expect(reads == 2 && wire.requests == [a])
        #expect(model.outcomes == [a: .added] && model.current == nil)
    }

    @Test func generationUsesOnlyVerifiedIndexerMatchesPrefersReadyAndNeverAddsAnything() async throws {
        let wire = Wire()
        let session = URLProtocolHarness.makeSession { try wire.respond($0) }
        defer { session.invalidateAndCancel() }
        let saved = try connection(session, service: .torBox)
        let model = emptyModel(saved)
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let ai = AIAssistantManager(database: database)
        let assistant = Assistant()
        let installed = await ai.registerProvider(kind: .openAI, provider: assistant)
        #expect(installed)
        let choices = await ai.listAssistants()
        let choice = try #require(choices.first)
        model.showAssistant()
        await model.generate(prompt: "Northern journeys", count: 2, recommend: {
            try await ai.recommendForList($0, count: $1, using: choice)
        }, search: { query, type in
            guard query == "Night Train 2024" && type == .movie else { return [] }
            return [release(a, seeders: 95), release(b, seeders: 1), release(c, seeders: 210, year: 1982),
                    release(d, seeders: 450, direct: true)]
        }, connection: { saved })
        #expect(model.page == .share && model.entries.map(\.id) == [b])
        #expect(model.unresolved == ["Northern Sky 2023"])
        #expect(wire.requests == ["cache"])
        #expect(assistant.prompts.withLock { $0 } == ["Northern journeys"])
        await ai.clearProviders()
        await #expect(throws: AIError.self) {
            try await ai.recommendForList("A different request", count: 1, using: choice)
        }
        #expect(assistant.prompts.withLock { $0.count } == 1)
    }

    #if os(visionOS)
    @Test func selectingTheFirstTransferDoesNotPushTheRowsAway() throws {
        for large in [false, true] {
            let width: CGFloat = large ? 348 : 590
            var heights: [CGFloat] = []
            for count in 0...2 {
                let view = DebridCloudTransferSelectionBar(selectedCount: count, loadedCount: 2, limit: 24,
                    onToggleLoaded: {}, onCancel: {}, onReview: {}, usesFilteredScope: true,
                    onShare: {}, canShare: count > 0)
                    .padding(20).frame(width: width).background(VPColor.abyss)
                    .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, large ? .accessibility5 : .large)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 1
                let image = try #require(renderer.uiImage)
                heights.append(image.size.height)
                if let path = ProcessInfo.processInfo.environment["VPSTUDIO_CLOUD_LIST_RENDER"] {
                    let name = "selection-\(Int(width))-\(count).png"
                    try #require(image.pngData()).write(to: URL(fileURLWithPath: path).appendingPathComponent(name))
                }
            }
            #expect(Set(heights).count == 1)
        }
    }

    @Test func renderedReviewSeparatesConsentAndResultsAtBothTextSizes() async throws {
        let wire = Wire(replies: [200, 503])
        let session = URLProtocolHarness.makeSession { try wire.respond($0) }
        defer { session.invalidateAndCancel() }
        let saved = try connection(session)
        let model = emptyModel(saved)
        let send = DebridHashListModel(scope: .init(identity: saved.identity, visible: [
            try DebridCloudTransfer(id: "list", title: "Night Train · Special Edition", sizeBytes: nil,
                status: .finished, fraction: 1, hash: b)
        ], loadedHashes: [b], isRefined: false, hasMore: false, selectedOnly: true))
        try capture(send, "share")
        let code = try await DebridHashList.encode([
            try #require(Entry(hash: a, name: "Northern Lights · 北")),
            try #require(Entry(hash: b, name: "Night Train · Special Edition")),
            try #require(Entry(hash: c, name: "Beyond the Strait"))
        ], includeNames: true)
        await model.paste(code)
        try capture(model, "review")
        model.prepareApproval()
        try capture(model, "confirm")
        #expect(wire.requests.isEmpty)
        await model.submit(try #require(model.approval)) { saved }
        try capture(model, "results")
    }

    private func capture(_ model: DebridHashListModel, _ name: String) throws {
        let view = DebridListReview(model: model, onCopy: { Issue.record("Unexpected copy") },
            onConfirm: { _ in Issue.record("Unexpected confirmation") })
        for large in [false, true] {
            let width: CGFloat = large ? 338 : 540
            let content = VStack(alignment: .leading, spacing: VPSpace.normal) {
                if let notice = model.notice { SettingsNoticeBanner(notice: .warning(notice)) }
                view.header
                ForEach(model.entries) { entry in view.row(entry) }
            }
            .padding(18).frame(width: width).background(VPColor.abyss)
            .toggleStyle(StaticSwitch())
            .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, large ? .accessibility5 : .large)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 1
            let image = try #require(renderer.uiImage)
            #expect(image.size.width == width && image.size.height > 200)
            if let path = ProcessInfo.processInfo.environment["VPSTUDIO_CLOUD_LIST_RENDER"] {
                try #require(image.pngData()).write(to: URL(fileURLWithPath: path)
                    .appendingPathComponent("\(name)-\(large ? "large" : "standard").png"))
            }
        }
    }

    // Native switches require a window. Keep the binding visible in the
    // detached label/row layout check without simulating a system interaction.
    private struct StaticSwitch: ToggleStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack {
                configuration.label.fixedSize(horizontal: false, vertical: true)
                Spacer()
                Text(configuration.isOn ? "On" : "Off")
            }
        }
    }
    #endif

    private func compressed(_ value: String, trailing: Bool = false) throws -> String {
        let data = Data(value.utf8)
        var length = compressBound(uLong(data.count))
        var buffer = [UInt8](repeating: 0, count: Int(length))
        let status = data.withUnsafeBytes { input in
            compress2(&buffer, &length, input.bindMemory(to: Bytef.self).baseAddress, uLong(input.count), Z_DEFAULT_COMPRESSION)
        }
        try #require(status == Z_OK)
        var encoded = Data(buffer.prefix(Int(length)))
        if trailing { encoded.append(1) }
        return "dshl1:" + encoded.base64EncodedString()
    }

    private func connection(_ session: URLSession, service: DebridServiceType = .realDebrid,
                            token: String = "test-only") throws -> Connection {
        let config = DebridConfig(id: "reviewed", serviceType: service, apiTokenRef: "")
        let account = try #require(DebridCloudTransferAccount(config: config))
        if service == .torBox {
            return Connection(account: account, token: token, provider: TorBoxService(apiToken: token, session: session))
        }
        return Connection(account: account, token: token, provider: RealDebridService(apiToken: token, session: session))
    }

    private func emptyModel(_ saved: Connection) -> DebridHashListModel {
        .init(scope: .init(identity: saved.identity, visible: [], loadedHashes: [], isRefined: false, hasMore: false))
    }

    private func release(_ hash: String, seeders: Int, year: Int = 2024, direct: Bool = false) -> TorrentResult {
        TorrentResult(infoHash: hash, title: "Night.Train.\(year).1080p", sizeBytes: 123, seeders: seeders,
            leechers: 0, quality: .hd1080p, codec: .h264, audio: .unknown, source: .unknown,
            hdr: .sdr, indexerName: "Fixture", directStreamURL: direct ? "https://example.invalid/video" : nil)
    }

    private struct Assistant: AIProvider {
        let providerKind = AIProviderKind.openAI
        let prompts = OSAllocatedUnfairLock(initialState: [String]())

        func complete(system: String, userMessage: String) async throws -> AIProviderResponse {
            prompts.withLock { $0.append(userMessage) }
            #expect(!system.contains("History") && !system.contains("Watchlist"))
            let data = """
            [{"title":"Night Train","type":"movie","year":2024,"reason":"Night"},
             {"title":"Northern Sky","type":"movie","year":2023,"reason":"Sky"}]
            """
            return .init(provider: .openAI, content: data, model: "mock", inputTokens: 12, outputTokens: 6)
        }
    }

    private final class Wire: Sendable {
        private let replies: [Int]
        private let calls = OSAllocatedUnfairLock(initialState: [String]())
        var requests: [String] { calls.withLock { $0 } }
        init(replies: [Int] = []) { self.replies = replies }

        func respond(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
            let url = try #require(request.url)
            let torBox = url.host == "api.torbox.app"
            #expect(torBox || url.host == "api.real-debrid.com")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-only")
            let a = String(repeating: "a", count: 40), b = String(repeating: "b", count: 40)
            var status = 200
            let json: String
            switch (request.httpMethod, url.path) {
            case ("GET", "/rest/1.0/torrents"):
                calls.withLock { $0.append("list") }
                json = #"[{"id":"t1","filename":"Northern Lights","hash":"\#(a)"},{"id":"t2","filename":"Night Train","hash":"\#(b)"}]"#
            case ("GET", "/v1/api/torrents/checkcached"):
                calls.withLock { $0.append("cache") }
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                #expect(query?.first { $0.name == "hash" }?.value == a + "," + b)
                json = #"{"success":true,"data":[{"hash":"\#(b)"}]}"#
            case ("POST", "/rest/1.0/torrents/addMagnet"), ("POST", "/v1/api/torrents/createtorrent"):
                let text = try body(request).removingPercentEncoding ?? ""
                let range = try #require(text.range(of: "magnet:?xt=urn:btih:"))
                let hash = String(text[range.upperBound...].prefix(40))
                #expect(!text.contains("&") && !text.contains("Train") && !text.contains("Lights"))
                let index = calls.withLock { log in log.append(hash); return log.count - 1 }
                try #require(replies.indices.contains(index))
                status = replies[index]
                if status == 200 {
                    json = torBox ? #"{"success":true,"data":{"torrent_id":21}}"# : #"{"id":"submitted-1"}"#
                } else if status == 202 {
                    json = #"{"success":false,"data":{"torrent_id":21}}"#
                } else {
                    json = "private-error"
                }
            default:
                Issue.record("Unexpected provider operation")
                throw DebridCloudTransferError.invalidPage
            }
            let headers = status == 307 ? ["Location":"/rest/1.0/torrents/addMagnet"] : [:]
            return (try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)),
                    Data(json.utf8))
        }

        private func body(_ request: URLRequest) throws -> String {
            if let data = request.httpBody { return String(decoding: data, as: UTF8.self) }
            let stream = try #require(request.httpBodyStream)
            stream.open()
            defer { stream.close() }
            var result = Data()
            var buffer = [UInt8](repeating: 0, count: 256)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count == 0 { return String(decoding: result, as: UTF8.self) }
                guard count > 0 else { throw DebridCloudTransferError.invalidPage }
                result.append(contentsOf: buffer.prefix(count))
            }
        }
    }
}
