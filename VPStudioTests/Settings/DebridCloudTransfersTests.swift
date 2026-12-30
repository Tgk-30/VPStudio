import Foundation
import os
import Testing
#if os(visionOS)
import SwiftUI
#endif
@testable import VPStudio

@Suite("Debrid Cloud Transfers", .serialized)
@MainActor
struct DebridCloudTransfersTests {
    @Test func exactHashesAndConservativeNameSizePairsProduceSeparateDuplicateGroups() throws {
        let firstHash = String(repeating: "a", count: 40), otherHash = String(repeating: "b", count: 40)
        func row(_ id: String, _ title: String?, _ size: Int64?, _ hash: String? = nil,
                 status: DebridCloudTransfer.Status = .finished) throws -> DebridCloudTransfer {
            try .init(id: id, title: title, sizeBytes: size, status: status, fraction: nil, hash: hash)
        }
        let rows = try [
            row("hash1", "Silent Hour", 900, firstHash),
            row("hash2", "Different name", nil, firstHash.uppercased(), status: .queued),
            row("differentHash", "Silent Hour", 900, otherHash),
            row("name1", "Harbor   Road.MKV", 2_098_000),
            row("name2", "harbor road.mp4", 2_097_152),
            row("wrongSize", "harbor road.mp4", 5_242_880),
            row("missingSize1", "harbor road.mp4", nil),
            row("missingSize2", "harbor road.mp4", nil),
            row("untitled1", nil, 2_097_152),
            row("untitled2", nil, 2_097_152),
        ]
        let duplicates = DebridCloudTransferRefinement.possibleDuplicateIDs(rows)
        #expect(duplicates == ["hash1", "hash2", "name1", "name2"])
        #expect(DebridCloudTransferRefinement.possibleDuplicateIDs([rows[0], rows[0]]).isEmpty)
        #expect(DebridCloudTransferRefinement.visibleRows(rows, filter: .ready, query: "",
            possibleDuplicates: duplicates).map(\.id) == ["hash1", "differentHash"])
        #expect(DebridCloudTransferRefinement.boundedQuery(String(repeating: "🌊", count: 400)).unicodeScalars.count == 160)
    }

    @Test func loadingTheNextPageFindsAPossibleDuplicateWithoutRepeatingOrReplacingSearch() async throws {
        let ledger = OSAllocatedUnfairLock(initialState: [Int]())
        let hash = String(repeating: "a", count: 40)
        let session = URLProtocolHarness.makeSession { request in
            let offset = try readOffset(request)
            try expectReadOnly(request, host: "api.real-debrid.com", path: "/rest/1.0/torrents", offset: offset)
            ledger.withLock { $0.append(offset) }
            let body = if offset == 0 {
                "[" + (0..<24).map { i in
                    #"{"id":"rd-\#(i)","filename":"\#(i == 0 ? "Résumé by the harbor" : "Filler \(i)")","status":"downloaded","hash":"\#(i == 0 ? hash : "")"}"#
                }.joined(separator: ",") + "]"
            } else {
                #"[{"id":"later","filename":"Unrelated title spelling","status":"downloaded","hash":"\#(hash)"}]"#
            }
            return try response(request, body: body)
        }
        defer { session.invalidateAndCancel() }
        let account = try #require(DebridCloudTransferAccount(config: .init(serviceType: .realDebrid, apiTokenRef: "fixture")))
        let model = DebridCloudTransfersModel()
        let connection = DebridCloudTransferConnection(account: account, token: "fixture",
            provider: RealDebridService(apiToken: "cloud-fixture-token", session: session))
        await model.load(fromStart: true) { connection }
        model.applyFilter(.duplicates)
        model.applySearch("  RESUME ")
        #expect(model.visibleRows.isEmpty && model.hasLoaded && model.nextOffset == 24)
        #expect(ledger.withLock { $0 } == [0])
        await model.load(fromStart: false) { connection }
        #expect(model.rows.count == 25 && model.nextOffset == nil)
        #expect(model.visibleRows.map(\.id) == ["rd-0"] && model.possibleDuplicateIDs == ["rd-0", "later"])
        #expect(model.filter == .duplicates && model.searchQuery == "  RESUME ")
        #expect(ledger.withLock { $0 } == [0, 24])
        model.applySearch("")
        #expect(model.visibleRows.map(\.id) == ["rd-0", "later"])
        await model.load(fromStart: true) { connection }
        #expect(model.filter == .duplicates && model.visibleRows.isEmpty && model.nextOffset == 24)
        #expect(ledger.withLock { $0 } == [0, 24, 0])
    }

    @Test func filteredBatchReviewNeverIncludesHiddenTransfersOrAnOldSelection() async throws {
        let hash = String(repeating: "a", count: 40)
        let session = URLProtocolHarness.makeSession { request in
            try expectReadOnly(request, host: "api.real-debrid.com", path: "/rest/1.0/torrents", offset: 0)
            return try response(request, body: """
                [{"id":"ready","filename":"Harbor original","status":"downloaded","hash":"\(hash)"},
                 {"id":"queued","filename":"Harbor copy","status":"queued","hash":"\(hash)"},
                 {"id":"other","filename":"Northern Lights","status":"downloaded","hash":"\(String(repeating: "b", count: 40))"}]
                """)
        }
        defer { session.invalidateAndCancel() }
        let account = try #require(DebridCloudTransferAccount(config: .init(serviceType: .realDebrid, apiTokenRef: "fixture")))
        let model = DebridCloudTransfersModel()
        let connection = DebridCloudTransferConnection(account: account, token: "fixture",
            provider: RealDebridService(apiToken: "cloud-fixture-token", session: session))
        await model.load(fromStart: true) { connection }
        let queued = try #require(model.rows.first { $0.id == "queued" })
        let other = try #require(model.rows.first { $0.id == "other" })
        model.beginSelection()
        model.toggleLoadedSelection()
        let old = try #require(model.proposedBulkRemoval())
        #expect(old.transfers.count == 3)
        model.applyFilter(.ready)
        model.applySearch("HARBOR")
        #expect(model.isSelecting && model.selectedTransferIDs.isEmpty && model.selectableTransferCount == 1)
        model.toggleSelection(for: queued)
        model.toggleSelection(for: other)
        #expect(model.selectedTransferIDs.isEmpty)
        model.toggleLoadedSelection()
        let review = try #require(model.proposedBulkRemoval())
        #expect(review.transfers.map(\.id) == ["ready"])
        model.confirmBulkRemoval(old)
        #expect(!model.isRemoving)

        model.applySearch("Harbor original")
        model.toggleLoadedSelection()
        let latest = try #require(model.proposedBulkRemoval())
        #expect(latest.transfers == review.transfers)
        model.confirmBulkRemoval(review)
        #expect(!model.isRemoving)
        model.confirmBulkRemoval(latest)
        var sent: [String] = []
        await model.performBulkRemoval(latest) { sent.append($0.transfer.id) }
        #expect(sent == ["ready"])
        #expect(model.visibleRows.isEmpty && model.possibleDuplicateIDs.isEmpty)
        #expect(model.rows.map(\.id) == ["queued", "other"])
        #expect(model.fileBrowser(for: other) == nil && model.proposedRemoval(for: queued) == nil)
        model.invalidate()
        #expect(model.filter == .all && model.searchQuery.isEmpty && model.visibleRows.isEmpty)
    }

    #if os(visionOS)
    @Test(arguments: [DebridCloudTransferRefinement.Filter.ready, .duplicates], [false, true])
    func refinedTransferControlsRenderScopeAndSelection(filter: DebridCloudTransferRefinement.Filter, largest: Bool) throws {
        let width: CGFloat = largest ? 362 : 650
        let size: DynamicTypeSize = largest ? .accessibility5 : .large
        var actions = 0
        let view = VStack(alignment: .leading, spacing: 18) {
            DebridCloudTransferFilterControl(filter: filter, matchedCount: 2, loadedCount: 24, isRefined: true,
                onFilter: { _ in actions += 1 })
            DebridCloudTransferSelectionBar(selectedCount: 1, loadedCount: 2, limit: 24,
                onToggleLoaded: { actions += 1 }, onCancel: { actions += 1 }, onReview: { actions += 1 },
                usesFilteredScope: true)
        }.padding(20).frame(width: width).background(VPColor.abyss)
            .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height >= VPSpace.minTapTarget)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_CLOUD_FILTER_RENDER"] {
            let name = "\(filter.rawValue)-\(largest ? "largest" : "standard").png"
            try #require(image.pngData()).write(to: URL(fileURLWithPath: output).appendingPathComponent(name))
        }
        #expect(actions == 0)
    }
    #endif

    @Test func torBoxUsesReadOnlyBoundedListAndKeepsCompletionSeparateFromProviderState() async throws {
        let session = URLProtocolHarness.makeSession { request in
            try expectReadOnly(request, host: "api.torbox.app", path: "/v1/api/torrents/mylist", offset: 24)
            let parameters = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems
            #expect(parameters?.contains(.init(name: "files", value: "false")) == true)
            return try response(request, body: """
                {"success":true,"data":[
                  {"id":8,"name":"Long transfer","download_state":"downloading","download_finished":false,"progress":0.42,"size":5000},
                  {"id":9,"name":"Not quite done","download_state":"completed","download_finished":false,"progress":1},
                  {"id":10,"name":"Completed","download_finished":true,"download_present":true},
                  {"id":11,"name":"Missing file","download_finished":true,"download_present":false}
                ]}
                """)
        }
        defer { session.invalidateAndCancel() }
        let provider = TorBoxService(apiToken: "cloud-fixture-token", session: session)
        let page = try await provider.cloudTransfers(offset: 24)
        #expect(page.transfers.map(\.id) == ["8", "9", "10", "11"])
        #expect(page.transfers.map(\.status) == [.downloading, .preparing, .finished, .needsAttention])
        #expect(page.transfers.first?.progress == 0.42)
        #expect(page.transfers.first?.sizeBytes == 5000)
        #expect(page.nextOffset == nil)
    }

    @Test func realDebridPagingUsesOffsetAndNormalizesProgressWithoutLinkFields() async throws {
        let requests = OSAllocatedUnfairLock(initialState: [Int]())
        let session = URLProtocolHarness.makeSession { request in
            let offset = try readOffset(request)
            try expectReadOnly(request, host: "api.real-debrid.com", path: "/rest/1.0/torrents", offset: offset)
            requests.withLock { $0.append(offset) }
            let output = offset == 0 ? (0..<24).map { index in
                #"{"id":"rd-\#(index)","filename":"File \#(index)","progress":42,"status":"downloading","links":["discarded"]}"#
            } : [#"{"id":"rd-24","filename":"Last file","progress":100,"status":"downloaded"}"#]
            return try response(request, body: "[" + output.joined(separator: ",") + "]")
        }
        defer { session.invalidateAndCancel() }
        let provider = RealDebridService(apiToken: "cloud-fixture-token", session: session)
        let model = DebridCloudTransfersModel()
        let account = try #require(DebridCloudTransferAccount(config: .init(serviceType: .realDebrid, apiTokenRef: "fixture")))
        let connection = DebridCloudTransferConnection(account: account, token: "fixture", provider: provider)
        await model.load(fromStart: true) { connection }
        #expect(model.rows.count == 24)
        #expect(model.rows.first?.progress == 0.42)
        #expect(model.nextOffset == 24)
        await model.load(fromStart: false) { connection }
        #expect(model.rows.map(\.id) == (0...24).map { "rd-\($0)" })
        #expect(model.rows.last?.status == .finished)
        #expect(model.nextOffset == nil)
        #expect(requests.withLock { $0 } == [0, 24])
    }

    @Test func returnedPageCannotPublishAfterTheSavedCredentialChanges() async throws {
        let session = URLProtocolHarness.makeSession { request in
            try response(request, body: #"[{"id":"old-account","filename":"Old account title","status":"downloaded"}]"#)
        }
        defer { session.invalidateAndCancel() }
        let provider = RealDebridService(apiToken: "cloud-fixture-token", session: session)
        let account = try #require(DebridCloudTransferAccount(config: .init(serviceType: .realDebrid, apiTokenRef: "fixture")))
        let model = DebridCloudTransfersModel()
        var lookups = 0
        await model.load(fromStart: true) {
            lookups += 1
            return .init(account: account, token: lookups == 1 ? "first" : "second", provider: provider)
        }
        #expect(lookups == 2)
        #expect(model.rows.isEmpty && !model.hasLoaded && !model.isLoading)
        #expect(model.message?.contains("saved account changed") == true)
    }

    @Test func rotatingTokenBeforeLoadMoreRestartsInsteadOfMixingAccounts() async throws {
        let offsets = OSAllocatedUnfairLock(initialState: [Int]())
        let session = URLProtocolHarness.makeSession { request in
            let offset = try readOffset(request)
            offsets.withLock { $0.append(offset) }
            let body: String
            switch request.value(forHTTPHeaderField: "Authorization") {
            case "Bearer first":
                body = "[" + (0..<24).map { #"{"id":"old-\#($0)"}"# }.joined(separator: ",") + "]"
            case "Bearer second":
                body = #"[{"id":"new","filename":"New account"}]"#
            default:
                Issue.record("Unexpected account request")
                body = "[]"
            }
            return try response(request, body: body)
        }
        defer { session.invalidateAndCancel() }
        let account = try #require(DebridCloudTransferAccount(config: .init(serviceType: .realDebrid, apiTokenRef: "fixture")))
        let model = DebridCloudTransfersModel()
        await model.load(fromStart: true) {
            .init(account: account, token: "first", provider: RealDebridService(apiToken: "first", session: session))
        }
        #expect(model.nextOffset == 24)
        await model.load(fromStart: false) {
            .init(account: account, token: "second", provider: RealDebridService(apiToken: "second", session: session))
        }
        #expect(model.rows.map(\.id) == ["new"])
        #expect(model.nextOffset == nil)
        #expect(offsets.withLock { $0 } == [0, 0])
    }

    @Test func savedAccountReaderUsesTheExactConfigurationEvenWhenBothAccountsUseRealDebrid() async throws {
        let seen = OSAllocatedUnfairLock(initialState: [String]())
        let session = URLProtocolHarness.makeSession { request in
            let credential = try #require(request.value(forHTTPHeaderField: "Authorization"))
            seen.withLock { $0.append(credential) }
            return try response(request, body: #"[{"id":"exact","filename":"Selected account"}]"#)
        }
        defer { session.invalidateAndCancel() }
        let db = try DatabaseManager(inMemoryNamed: "cloud-accounts-\(UUID())")
        try await db.migrate()
        let secrets = TestSecretStore()
        let manager = DebridManager(database: db, secretStore: secrets, serviceFactory: { _, token in
            RealDebridService(apiToken: token, session: session)
        })
        let selected = try await manager.persistConfiguration(.init(id: "chosen", serviceType: .realDebrid, apiTokenRef: ""),
            token: "chosen-fixture")
        _ = try await manager.persistConfiguration(.init(id: "other", serviceType: .realDebrid, apiTokenRef: ""),
            token: "other-fixture")
        let saved = try await db.fetchAllDebridConfigs()
        let account = try #require(DebridCloudTransferAccount(config: selected))
        let model = DebridCloudTransfersModel()
        await model.load(fromStart: true) { try await manager.cloudTransferConnection(for: account) }
        #expect(model.rows.map(\.title) == ["Selected account"])
        #expect(seen.withLock { $0 } == ["Bearer chosen-fixture"])
        #expect(try await db.fetchAllDebridConfigs() == saved)
    }

    @Test func invalidatingTheScreenRejectsAnAlreadyFetchedPage() async throws {
        let session = URLProtocolHarness.makeSession { request in
            try response(request, body: #"[{"id":"in-flight","filename":"In-flight response"}]"#)
        }
        defer { session.invalidateAndCancel() }
        let account = try #require(DebridCloudTransferAccount(config: .init(serviceType: .realDebrid, apiTokenRef: "fixture")))
        let model = DebridCloudTransfersModel()
        let connection = DebridCloudTransferConnection(account: account, token: "fixture",
            provider: RealDebridService(apiToken: "cloud-fixture-token", session: session))
        let (checking, announceCheck) = AsyncStream<Void>.makeStream()
        let (release, resumeCheck) = AsyncStream<Void>.makeStream()
        defer { announceCheck.finish(); resumeCheck.finish() }
        var lookups = 0

        let load = Task {
            await model.load(fromStart: true) {
                lookups += 1
                if lookups == 2 {
                    announceCheck.finish()
                    for await _ in release {}
                }
                return connection
            }
        }
        for await _ in checking {}
        model.invalidate()
        resumeCheck.finish()
        await load.value

        #expect(lookups == 2)
        #expect(model.rows.isEmpty && !model.hasLoaded && !model.isLoading)
        #expect(model.message == nil)
    }

    @Test func repeatedPageStopsAndAProviderDenialDoesNotLookEmpty() async throws {
        let deny = OSAllocatedUnfairLock(initialState: false)
        let session = URLProtocolHarness.makeSession { request in
            if deny.withLock({ $0 }) { return try response(request, body: #"{"detail":"fixture-private-value"}"#, status: 403) }
            let body = "[" + (0..<24).map { #"{"id":"rd-\#($0)"}"# }.joined(separator: ",") + "]"
            return try response(request, body: body)
        }
        defer { session.invalidateAndCancel() }
        let provider = RealDebridService(apiToken: "cloud-fixture-token", session: session)
        let account = try #require(DebridCloudTransferAccount(config: .init(serviceType: .realDebrid, apiTokenRef: "fixture")))
        let connection = DebridCloudTransferConnection(account: account, token: "fixture", provider: provider)
        let model = DebridCloudTransfersModel()
        await model.load(fromStart: true) { connection }
        await model.load(fromStart: false) { connection }
        #expect(model.rows.count == 24)
        #expect(model.nextOffset == nil)
        #expect(model.message?.contains("repeated the same transfers") == true)

        deny.withLock { $0 = true }
        await model.load(fromStart: true) { connection }
        #expect(model.rows.isEmpty && !model.hasLoaded)
        #expect(model.message?.contains("didn't allow access") == true)
        #expect(model.message?.contains("fixture-private-value") == false)
    }

    @Test func onlyActiveSupportedConfigurationsCanExposeTransfers() {
        #expect(DebridCloudTransferAccount(config: .init(serviceType: .offcloud, apiTokenRef: "fixture")) == nil)
        #expect(DebridCloudTransferAccount(config: .init(serviceType: .torBox, apiTokenRef: "fixture", isActive: false)) == nil)
        #expect(DebridCloudTransferAccount(config: .init(serviceType: .torBox, apiTokenRef: "fixture"))?.service == .torBox)
    }
}

private func readOffset(_ request: URLRequest) throws -> Int {
    let url = try #require(request.url)
    let raw = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems?.first(where: { $0.name == "offset" })?.value)
    return try #require(Int(raw))
}

private func expectReadOnly(_ request: URLRequest, host: String, path: String, offset: Int) throws {
    let url = try #require(request.url)
    let parameters = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
    #expect(url.host == host && url.path == path)
    #expect(request.httpMethod == "GET")
    #expect(request.httpBody == nil)
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer cloud-fixture-token")
    #expect(parameters?.contains(.init(name: "limit", value: "24")) == true)
    #expect(parameters?.contains(where: { $0.name == "token" }) == false)
    #expect(try readOffset(request) == offset)
}

private func response(_ request: URLRequest, body: String, status: Int = 200) throws -> (HTTPURLResponse, Data) {
    let url = try #require(request.url)
    let reply = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
    return (reply, Data(body.utf8))
}
