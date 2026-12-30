import Foundation
import os
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Confirmed cloud transfer removal", .serialized)
@MainActor
struct DebridCloudRemovalTests {
    @Test(arguments: [DebridServiceType.torBox, .realDebrid])
    func reviewedBatchRemovesOnlyTheSelectedTransfersInDisplayOrder(service: DebridServiceType) async throws {
        let wire = RemovalWire(service: service, allowedIDs: [127, 129])
        let session = URLProtocolHarness.makeSession(handler: wire.reply)
        defer { session.invalidateAndCancel() }
        let fixture = try await makeFixture(service, session: session)
        let rows = fixture.model.rows
        fixture.model.beginSelection()
        fixture.model.toggleLoadedSelection()
        #expect(fixture.model.selectedTransferIDs.count == 23)
        #expect(!fixture.model.selectedTransferIDs.contains(try #require(rows.last).id))
        fixture.model.toggleLoadedSelection()
        fixture.model.toggleSelection(for: rows[2])
        fixture.model.toggleSelection(for: rows[0])
        let review = try #require(fixture.model.proposedBulkRemoval())
        #expect(review.transfers == [rows[0], rows[2]] && wire.calls == ["list"])
        fixture.model.confirmBulkRemoval(review)
        #expect(fixture.model.isRemoving && !fixture.model.isSelecting && wire.calls == ["list"])
        await fixture.model.performBulkRemoval(review) { request in
            await fixture.model.performBulkRemoval(review) { _ in Issue.record("Batch began twice") }
            try await fixture.manager.removeCloudTransfer(request, confirmBatchOwnership: {
                try await fixture.model.requireActiveBulkRemoval(review.id)
            })
        }
        fixture.model.confirmBulkRemoval(review)
        #expect(!fixture.model.isRemoving && wire.stepsWithID == ["list", "detail:127", "remove:127", "detail:129", "remove:129"])
        #expect(fixture.model.rows == rows.filter { $0 != rows[0] && $0 != rows[2] })
        #expect(fixture.model.nextOffset == nil && fixture.model.removalNotice?.tone == .success)
    }

    @Test func anUncertainReplyStopsBeforeTheNextItemAndRetainsTheUnconfirmedRow() async throws {
        let wire = RemovalWire(service: .realDebrid, removalStatus: 503, allowedIDs: [127, 128, 129], uncertainID: 128)
        let session = URLProtocolHarness.makeSession(handler: wire.reply)
        defer { session.invalidateAndCancel() }
        let fixture = try await makeFixture(.realDebrid, session: session)
        let rows = fixture.model.rows
        fixture.model.beginSelection()
        for row in rows.prefix(3) { fixture.model.toggleSelection(for: row) }
        let review = try #require(fixture.model.proposedBulkRemoval())
        fixture.model.confirmBulkRemoval(review)
        await fixture.model.performBulkRemoval(review) { try await fixture.manager.removeCloudTransfer($0) }
        #expect(wire.stepsWithID == ["list", "detail:127", "remove:127", "detail:128", "remove:128"])
        #expect(fixture.model.rows == Array(rows.dropFirst()) && fixture.model.nextOffset == nil)
        #expect(!fixture.model.isRemoving && !fixture.model.canBeginSelection)
        #expect(fixture.model.removalNotice?.message == "1 of 3 removals confirmed. The last removal wasn’t confirmed. Refresh before making changes.")
        await fixture.model.load(fromStart: true) { try await fixture.manager.cloudTransferConnection(for: fixture.account) }
        #expect(fixture.model.canBeginSelection && fixture.model.removalNotice == nil)
        #expect(wire.stepsWithID.last == "list")
    }

    @Test func staleReviewCannotConfirmAfterSelectionChangesOrAccountReloads() async throws {
        let wire = RemovalWire(service: .realDebrid)
        let session = URLProtocolHarness.makeSession(handler: wire.reply)
        defer { session.invalidateAndCancel() }
        let fixture = try await makeFixture(.realDebrid, session: session)
        let row = try #require(fixture.model.rows.first)
        fixture.model.beginSelection()
        fixture.model.toggleSelection(for: row)
        let initial = try #require(fixture.model.proposedBulkRemoval())
        fixture.model.toggleSelection(for: row)
        fixture.model.toggleSelection(for: row)
        fixture.model.confirmBulkRemoval(initial)
        #expect(!fixture.model.isRemoving && fixture.model.isSelecting)
        let current = try #require(fixture.model.proposedBulkRemoval())
        fixture.model.invalidate()
        await fixture.model.load(fromStart: true) { try await fixture.manager.cloudTransferConnection(for: fixture.account) }
        fixture.model.beginSelection()
        fixture.model.toggleSelection(for: row)
        fixture.model.confirmBulkRemoval(current)
        #expect(!fixture.model.isRemoving && wire.calls == ["list", "list"])
    }

    @Test func aChangedCredentialBetweenConfirmedItemsNeverReceivesTheNextMutation() async throws {
        let wire = RemovalWire(service: .realDebrid, allowedIDs: [127, 128])
        let session = URLProtocolHarness.makeSession(handler: wire.reply)
        defer { session.invalidateAndCancel() }
        let fixture = try await makeFixture(.realDebrid, session: session)
        fixture.model.beginSelection()
        for row in fixture.model.rows.prefix(2) { fixture.model.toggleSelection(for: row) }
        let review = try #require(fixture.model.proposedBulkRemoval())
        fixture.model.confirmBulkRemoval(review)
        await fixture.model.performBulkRemoval(review) { request in
            try await fixture.manager.removeCloudTransfer(request, confirmBatchOwnership: {
                try await fixture.model.requireActiveBulkRemoval(review.id)
            })
            if request.transfer.id == "rd-127" {
                _ = try await fixture.manager.persistConfiguration(fixture.config, token: "replacement-fixture")
            }
        }
        #expect(wire.stepsWithID == ["list", "detail:127", "remove:127"])
        #expect(fixture.model.rows.isEmpty && !fixture.model.isRemoving)
        #expect(fixture.model.removalNotice?.message.contains("1 of 2 removals confirmed. The saved account changed.") == true)
    }

    @Test func leavingTheAccountDuringAProviderDetailReadRevokesTheBatchBeforeDispatch() async throws {
        let (detail, started) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let wire = RemovalWire(service: .realDebrid, onDetail: {
            started.yield(())
            started.finish()
            guard release.wait(timeout: .now() + 5) == .success else { throw CancellationError() }
        })
        let session = URLProtocolHarness.makeSession(handler: wire.reply)
        defer { session.invalidateAndCancel(); started.finish() }
        let fixture = try await makeFixture(.realDebrid, session: session)
        fixture.model.beginSelection()
        for row in fixture.model.rows.prefix(2) { fixture.model.toggleSelection(for: row) }
        let review = try #require(fixture.model.proposedBulkRemoval())
        fixture.model.confirmBulkRemoval(review)
        let removal = Task {
            await fixture.model.performBulkRemoval(review) { row in
                try await fixture.manager.removeCloudTransfer(row, confirmBatchOwnership: {
                    try await fixture.model.requireActiveBulkRemoval(review.id)
                })
            }
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(7))
            started.finish()
        }
        defer { timeout.cancel(); release.signal(); removal.cancel() }
        var arrival = detail.makeAsyncIterator()
        try #require(await arrival.next() != nil)
        fixture.model.invalidate()
        release.signal()
        await removal.value
        #expect(wire.stepsWithID == ["list", "detail:127"])
        #expect(!fixture.model.isRemoving && fixture.model.rows.isEmpty)
    }

    @Test func selectionNeverSilentlyTruncatesAnAllLoadedRequestPastTheCap() async throws {
        let ledger = OSAllocatedUnfairLock(initialState: [Int]())
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            try #require(request.httpMethod == "GET" && url.path == "/rest/1.0/torrents")
            let offsetItem = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "offset" }
            let offset = try #require(offsetItem?.value.flatMap(Int.init))
            ledger.withLock { $0.append(offset) }
            let rows = try JSONSerialization.data(withJSONObject: (offset..<offset + 24).map {
                ["id": "rd-\($0)", "filename": "Fixture \($0)", "hash": String(repeating: "a", count: 40)]
            })
            return (try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)), rows)
        }
        defer { session.invalidateAndCancel() }
        let fixture = try await makeFixture(.realDebrid, session: session)
        await fixture.model.load(fromStart: false) { try await fixture.manager.cloudTransferConnection(for: fixture.account) }
        #expect(fixture.model.selectableTransferCount == 48)
        fixture.model.beginSelection()
        fixture.model.toggleLoadedSelection()
        #expect(fixture.model.proposedBulkRemoval() == nil)
        for row in fixture.model.rows { fixture.model.toggleSelection(for: row) }
        #expect(fixture.model.proposedBulkRemoval()?.transfers.count == 24)
        await fixture.model.load(fromStart: false) { try await fixture.manager.cloudTransferConnection(for: fixture.account) }
        #expect(ledger.withLock { $0 } == [0, 24])
    }

    #if os(visionOS)
    @Test(arguments: [false, true])
    func batchReviewRendersTheExactTitlesAndKeepsBothActions(largest: Bool) throws {
        let transfers = try [
            DebridCloudTransfer(id: "1", title: "Northern Lights", sizeBytes: 1800, status: .finished, fraction: 1),
            DebridCloudTransfer(id: "2", title: "Harbor Road", sizeBytes: nil, status: .queued, fraction: nil),
        ]
        var actions = 0
        let approval = DebridCloudRemovalConfirmation(transfers: transfers, providerName: "TorBox",
            accountLabel: "Test account", onCancel: { actions += 1 }, onRemove: { actions += 1 })
        let bar = DebridCloudTransferSelectionBar(selectedCount: 2, loadedCount: 8, limit: 24,
            onToggleLoaded: { actions += 1 }, onCancel: { actions += 1 }, onReview: { actions += 1 })
        let width: CGFloat = largest ? 362 : 640
        let size: DynamicTypeSize = largest ? .accessibility5 : .large
        func capture(_ view: some View, _ name: String) throws {
            let renderer = ImageRenderer(content: view.frame(width: width).background(VPColor.abyss)
                .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size))
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            #expect(image.size.width == width && image.size.height >= VPSpace.minTapTarget)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_CLOUD_BATCH_RENDER"] {
                try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                    .appendingPathComponent("\(name)-\(largest ? "largest" : "standard").png"))
            }
        }
        try capture(VStack(spacing: 0) { approval.details; Divider(); approval.actions }, "review")
        try capture(bar.padding(20), "select")
        #expect(actions == 0)
    }
    #endif

    @Test(arguments: [DebridServiceType.torBox, .realDebrid])
    func confirmationRemovesOnlyTheExactSelectedRow(service: DebridServiceType) async throws {
        let wire = RemovalWire(service: service)
        let session = URLProtocolHarness.makeSession(handler: wire.reply)
        defer { session.invalidateAndCancel() }
        let fixture = try await makeFixture(service, session: session)
        let saved = try await fixture.database.fetchAllDebridConfigs()
        let originalIDs = fixture.model.rows.map(\.id)
        #expect(originalIDs.count == 24 && fixture.model.nextOffset == 24)
        let row = try #require(fixture.model.rows.first)
        let withoutHash = try #require(fixture.model.rows.last)
        #expect(fixture.model.proposedRemoval(for: withoutHash) == nil)
        let proposal = try #require(fixture.model.proposedRemoval(for: row))
        #expect(wire.calls == ["list"])
        #expect(!fixture.model.isRemoving && fixture.model.rows.map(\.id) == originalIDs)

        fixture.model.confirmRemoval(proposal)
        #expect(fixture.model.isRemoving && wire.calls == ["list"])
        await fixture.model.performRemoval(proposal) { request in
            // A repeated .task start cannot dispatch the same confirmation again.
            await fixture.model.performRemoval(request) { _ in Issue.record("Confirmation replayed") }
            try await fixture.manager.removeCloudTransfer(request)
        }
        fixture.model.confirmRemoval(proposal)
        #expect(!fixture.model.isRemoving && wire.calls == ["list", "detail", "remove"])
        #expect(fixture.model.rows.map(\.id) == Array(originalIDs.dropFirst()))
        #expect(fixture.model.nextOffset == nil)
        #expect(fixture.model.removalNotice?.tone == .success)
        #expect(try await fixture.database.fetchAllDebridConfigs() == saved)
    }

    @Test(arguments: [DebridServiceType.torBox, .realDebrid])
    func staleHashDoesNotSendAMutation(service: DebridServiceType) async throws {
        let wire = RemovalWire(service: service, detailHash: String(repeating: "b", count: 40))
        let session = URLProtocolHarness.makeSession(handler: wire.reply)
        defer { session.invalidateAndCancel() }
        let fixture = try await makeFixture(service, session: session)
        let row = try #require(fixture.model.rows.first)
        let proposal = try #require(fixture.model.proposedRemoval(for: row))
        fixture.model.confirmRemoval(proposal)
        await fixture.model.performRemoval(proposal) { try await fixture.manager.removeCloudTransfer($0) }
        #expect(wire.calls == ["list", "detail"])
        #expect(fixture.model.rows.first == row && fixture.model.nextOffset == nil)
        #expect(fixture.model.proposedRemoval(for: row) == nil)
        #expect(fixture.model.removalNotice?.message.contains("transfer changed") == true)
    }

    @Test(arguments: [503, 307, 200])
    func uncertainRealDebridResponseCannotRetryOrRemoveTheRow(status: Int) async throws {
        try await verifyUnconfirmed(RemovalWire(service: .realDebrid, removalStatus: status))
    }

    @Test func torBoxSuccessMustBeExplicit() async throws {
        try await verifyUnconfirmed(RemovalWire(service: .torBox, confirmsTorBox: false))
    }

    @Test func rotatingTheSameAccountDuringTheDetailReadBlocksDispatch() async throws {
        let (detailStarted, started) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let wire = RemovalWire(service: .realDebrid, onDetail: {
            started.yield(())
            started.finish()
            guard release.wait(timeout: .now() + 4) == .success else {
                Issue.record("Timed out waiting for the test credential change")
                throw CancellationError()
            }
        })
        let session = URLProtocolHarness.makeSession(handler: wire.reply)
        defer { session.invalidateAndCancel(); started.finish() }
        let fixture = try await makeFixture(.realDebrid, session: session)
        let row = try #require(fixture.model.rows.first)
        let confirmation = try #require(fixture.model.proposedRemoval(for: row))
        fixture.model.confirmRemoval(confirmation)
        let removal = Task {
            await fixture.model.performRemoval(confirmation) { try await fixture.manager.removeCloudTransfer($0) }
        }
        let deadline = Task {
            try await Task.sleep(for: .seconds(6))
            started.finish()
        }
        // Always release the fixture, including on test/DB failure.
        defer { deadline.cancel(); release.signal(); removal.cancel() }
        var arrival = detailStarted.makeAsyncIterator()
        try #require(await arrival.next() != nil)
        _ = try await fixture.manager.persistConfiguration(fixture.config, token: "rotated-fixture")
        release.signal()
        await removal.value
        #expect(wire.calls == ["list", "detail"])
        #expect(fixture.model.rows.isEmpty && !fixture.model.isRemoving && !fixture.model.hasLoaded)
        #expect(fixture.model.removalNotice?.message.contains("saved account changed") == true)
    }

    private func verifyUnconfirmed(_ wire: RemovalWire) async throws {
        let session = URLProtocolHarness.makeSession(handler: wire.reply)
        defer { session.invalidateAndCancel() }
        let fixture = try await makeFixture(wire.service, session: session)
        let row = try #require(fixture.model.rows.first)
        let request = try #require(fixture.model.proposedRemoval(for: row))
        fixture.model.confirmRemoval(request)
        await fixture.model.performRemoval(request) { try await fixture.manager.removeCloudTransfer($0) }
        #expect(wire.calls == ["list", "detail", "remove"])
        #expect(fixture.model.rows.count == 24 && fixture.model.rows.first == row)
        #expect(fixture.model.nextOffset == nil && fixture.model.proposedRemoval(for: row) == nil)
        #expect(fixture.model.removalNotice?.message.contains("wasn’t confirmed") == true)
        await fixture.model.load(fromStart: true) { try await fixture.manager.cloudTransferConnection(for: fixture.account) }
        #expect(wire.calls == ["list", "detail", "remove", "list"])
        #expect(fixture.model.proposedRemoval(for: row) != nil && fixture.model.removalNotice == nil)
    }

    private func makeFixture(_ service: DebridServiceType, session: URLSession) async throws
        -> (manager: DebridManager, database: DatabaseManager, config: DebridConfig,
            account: DebridCloudTransferAccount, model: DebridCloudTransfersModel) {
        let database = try DatabaseManager(inMemoryNamed: "cloud-removal-\(UUID())")
        try await database.migrate()
        let manager = DebridManager(database: database, secretStore: TestSecretStore(), serviceFactory: { type, token in
            if type == .realDebrid { return RealDebridService(apiToken: token, session: session) }
            return TorBoxService(apiToken: token, session: session)
        })
        let config = try await manager.persistConfiguration(.init(id: "chosen", serviceType: service, apiTokenRef: ""),
            token: "chosen-fixture")
        _ = try await manager.persistConfiguration(.init(id: "other", serviceType: service, apiTokenRef: ""),
            token: "other-fixture")
        let account = try #require(DebridCloudTransferAccount(config: config))
        let model = DebridCloudTransfersModel()
        await model.load(fromStart: true) { try await manager.cloudTransferConnection(for: account) }
        return (manager, database, config, account, model)
    }
}

private final class RemovalWire: Sendable {
    private static let hash = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    let service: DebridServiceType
    let detailHash: String
    let removalStatus: Int?
    let confirmsTorBox: Bool
    let allowedIDs: Set<Int>
    let uncertainID: Int?
    let onDetail: @Sendable () throws -> Void
    private let requests = OSAllocatedUnfairLock(initialState: [String]())
    var stepsWithID: [String] { requests.withLock { $0 } }
    var calls: [String] { stepsWithID.map { String($0.prefix { $0 != ":" }) } }

    init(service: DebridServiceType, detailHash: String = RemovalWire.hash, removalStatus: Int? = nil,
         confirmsTorBox: Bool = true, allowedIDs: Set<Int> = [127], uncertainID: Int? = nil,
         onDetail: @escaping @Sendable () throws -> Void = {}) {
        self.service = service
        self.detailHash = detailHash
        self.removalStatus = removalStatus
        self.confirmsTorBox = confirmsTorBox
        self.allowedIDs = allowedIDs
        self.uncertainID = uncertainID
        self.onDetail = onDetail
    }

    func reply(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        let torBox = service == .torBox
        #expect(url.host == (torBox ? "api.torbox.app" : "api.real-debrid.com"))
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer chosen-fixture")
        let listPath = torBox ? "/v1/api/torrents/mylist" : "/rest/1.0/torrents"
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let step: String
        let json: String
        var status = 200
        var headers: [String: String] = [:]
        switch (request.httpMethod, url.path) {
        case ("GET", listPath) where !query.contains(where: { $0.name == "id" }):
            step = "list"
            let rows = (127...150).map { id -> String in
                let identifier = torBox ? String(id) : "\"rd-\(id)\""
                let hash = id == 150 ? "" : ",\"hash\":\"\(Self.hash)\""
                return "{\"id\":\(identifier)\(hash)}"
            }.joined(separator: ",")
            json = torBox ? "{\"success\":true,\"data\":[\(rows)]}" : "[\(rows)]"
        case ("GET", "/v1/api/torrents/mylist") where torBox:
            let id = try #require(query.first { $0.name == "id" }?.value.flatMap(Int.init))
            try #require(allowedIDs.contains(id))
            step = "detail:\(id)"
            #expect(Set(query) == Set([.init(name: "id", value: "\(id)"), .init(name: "files", value: "false"),
                                       .init(name: "bypass_cache", value: "true")]))
            try onDetail()
            json = "{\"success\":true,\"data\":{\"id\":\(id),\"hash\":\"\(detailHash.uppercased())\"}}"
        case ("GET", let path) where !torBox && path.hasPrefix("/rest/1.0/torrents/info/rd-"):
            let id = try #require(Int(path.dropFirst("/rest/1.0/torrents/info/rd-".count)))
            try #require(allowedIDs.contains(id))
            step = "detail:\(id)"
            #expect(request.cachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
            try onDetail()
            json = "{\"id\":\"rd-\(id)\",\"hash\":\"\(detailHash.uppercased())\"}"
        case ("POST", "/v1/api/torrents/controltorrent") where torBox:
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let payload = try #require(try JSONSerialization.jsonObject(with: body(request)) as? [String: Any])
            #expect(Set(payload.keys) == ["torrent_id", "operation", "all"])
            let id = try #require(payload["torrent_id"] as? Int)
            try #require(allowedIDs.contains(id))
            step = "remove:\(id)"
            #expect(payload["operation"] as? String == "delete")
            #expect(payload["all"] as? Bool == false)
            json = "{\"success\":\(confirmsTorBox)}"
        case ("DELETE", let path) where !torBox && path.hasPrefix("/rest/1.0/torrents/delete/rd-"):
            let id = try #require(Int(path.dropFirst("/rest/1.0/torrents/delete/rd-".count)))
            try #require(allowedIDs.contains(id))
            step = "remove:\(id)"
            status = uncertainID == nil || uncertainID == id ? removalStatus ?? 204 : 204
            if status == 307 { headers["Location"] = "/rest/1.0/torrents/delete/rd-128" }
            json = ""
        default:
            Issue.record("Unexpected provider request")
            throw DebridCloudTransferError.removalUnavailable
        }
        requests.withLock { $0.append(step) }
        return (try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)),
                Data(json.utf8))
    }

    private func body(_ request: URLRequest) throws -> Data {
        if let data = request.httpBody { return data }
        let stream = try #require(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 256)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count == 0 { return result }
            guard count > 0 else { throw DebridCloudTransferError.removalUnavailable }
            result.append(contentsOf: buffer.prefix(count))
        }
    }
}
