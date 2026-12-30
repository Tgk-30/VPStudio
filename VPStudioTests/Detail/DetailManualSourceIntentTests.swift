import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Manual source intent")
struct DetailManualSourceIntentTests {
    @Test(arguments: [false, true], [false, true])
    @MainActor func aHeldReadyLinkReleasesItsRowAndCannotReplaceAnImmediateRetry(server: Bool, cancels: Bool) async throws {
        let backend = ManualSourceBackend(holdsFirstReadyLink: true)
        let model = try await makeModel(backend)
        var source = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Ready source", cached: true)
        if server { source.resolutionAuthority = .yawfStream }
        defer { Task { await backend.releaseReadyLink() } }
        var outcome: DetailManualPlaybackSource?
        let original = Task { @MainActor in
            outcome = await model.resolveManualPlaybackSource(torrent: source, intent: .readyOnly,
                readyLinkBudget: cancels ? .seconds(20) : .milliseconds(350))
        }
        defer { original.cancel() }
        try await waitUntil { await backend.hasHeldReadyLink }
        #expect(model.isLoading(.streamResolution))
        if cancels { original.cancel() }
        try await waitUntil { outcome != nil }
        if cancels {
            guard case .superseded? = outcome else { Issue.record("Canceled row delivered a result"); return }
        } else {
            guard case .readyLinkTimedOut? = outcome else { Issue.record("Expected a ready-only timeout"); return }
        }
        #expect(!model.isLoading(.streamResolution) && model.error == nil && model.streams.isEmpty)
        #expect(await backend.hasHeldReadyLink)

        let retry = await model.resolveManualPlaybackSource(torrent: source, intent: .readyOnly)
        guard case .ready(let stream) = retry else { Issue.record("The new ready attempt did not complete"); return }
        #expect(stream.fileName == "fresh.mp4")
        #expect(model.streams.map(\.fileName) == ["fresh.mp4"])
        await backend.releaseReadyLink()
        try await waitUntil { await backend.didDeliverHeldLink }
        try await Task.sleep(for: .milliseconds(30))
        let expected: ManualSourceBackend.Call = server ? .serverReady : .ready
        #expect(await backend.calls == [expected, expected])
        #expect(model.streams.map(\.fileName) == ["fresh.mp4"])
        #expect(!model.isLoading(.streamResolution) && model.error == nil)
    }

    @Test @MainActor func deliberateWaitStillUsesTheTransferPathRatherThanTheReadyLimit() async throws {
        let backend = ManualSourceBackend()
        let model = try await makeModel(backend)
        let source = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Transfer choice")
        let result = await model.resolveManualPlaybackSource(torrent: source, intent: .waitForTransfer, readyLinkBudget: .zero)
        guard case .ready(let stream) = result else { Issue.record("Wait & Play used the ready deadline"); return }
        #expect(stream.fileName == "wait.mp4")
        #expect(await backend.calls == [.wait])
    }

    @Test(arguments: [false, true])
    @MainActor func cancelOpeningReleasesTheChooserBeforeTheProviderReturns(server: Bool) async throws {
        var waiting = Fixtures.torrent(hash: String(repeating: "c", count: 40), title: "Wait choice")
        if server { waiting.resolutionAuthority = .yawfStream }
        let ready = Fixtures.torrent(hash: String(repeating: "d", count: 40), title: "Ready choice", cached: true)
        let backend = ManualSourceBackend(holdsFirstReadyLink: true, rows: [waiting, ready], holdsTransfer: true)
        let model = try await makeModel(backend)
        await model.searchTorrents()
        model.torrentSearch.setPickerScope(readyOnly: false)
        let choices = model.torrentSearch.results.map(\.id)
        try #require(choices.count == 2)
        let original = Task { @MainActor in
            await model.resolveManualPlaybackSource(torrent: waiting, intent: .waitForTransfer)
        }
        defer { original.cancel(); Task { await backend.releaseTransfer() } }
        try await waitUntil { await backend.hasHeldTransfer }
        #expect(model.isLoading(.streamResolution))
        original.cancel()
        #if !VPSTUDIO_CHOOSER_BASELINE
        model.cancelManualSourceResolution()
        #endif
        #expect(!model.isLoading(.streamResolution))
        #expect(await backend.hasHeldTransfer)
        #expect(!model.torrentSearch.pickerFilters.instantOnly)
        #expect(model.torrentSearch.results.map(\.id) == choices)

        let alternate = await model.resolveManualPlaybackSource(torrent: ready, intent: .readyOnly)
        guard case .ready(let stream) = alternate else { Issue.record("The alternate ready copy was not admitted"); return }
        #expect(stream.fileName == "fresh.mp4")
        await backend.releaseTransfer()
        guard case .superseded = await original.value else { Issue.record("Cancelled transfer returned a handoff"); return }
        #expect(await backend.calls == [server ? .server : .wait, .ready])
        #expect(model.streams.map(\.fileName) == ["fresh.mp4"])
        #expect(model.error == nil && !model.isLoading(.streamResolution))
    }

    @Test(arguments: [false, true], ["quality", "size"])
    @MainActor func aReadyLinkCannotUseTheSourceLimitsFromBeforeItResolved(server: Bool, limit: String) async throws {
        let backend = ManualSourceBackend(holdsFirstReadyLink: true, returnsLargeFirstFile: true)
        let (model, settings) = try await makeModelWithSettings(backend)
        var source = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Unknown size and quality",
            quality: .unknown, cached: true, sizeBytes: 0)
        if server { source.resolutionAuthority = .yawfStream }
        let request = Task { @MainActor in
            await model.resolveManualPlaybackSource(torrent: source, intent: .readyOnly)
        }
        defer { request.cancel(); Task { await backend.releaseReadyLink() } }
        try await waitUntil { await backend.hasHeldReadyLink }
        var limits = SourceFilterOptions.default
        if limit == "quality" { limits.maximumQuality = .hd720p }
        else {
            limits.preset = .custom
            limits.maximumSizeGB = 1
        }
        try await settings.saveSourceFilterOptions(limits)
        #expect(try await SourceFilterOptions.load(settings: settings) == limits)
        await backend.releaseReadyLink()

        switch await request.value {
        case .failed: break
        default: Issue.record("The original limits still admitted a disallowed ready file")
        }
        #expect(model.streams.isEmpty)
        #expect(model.torrentSearch.sourceFilterOptions == limits)
        let readyCall: ManualSourceBackend.Call = server ? .serverReady : .ready
        #expect(await backend.calls == [readyCall])
        let retry = await model.resolveManualPlaybackSource(torrent: source, intent: .readyOnly)
        guard case .ready(let stream) = retry else { Issue.record("The smaller ready copy should still open"); return }
        #expect(stream.fileName == "fresh.mp4" && stream.quality == .hd720p)
        #expect(model.streams.map(\.fileName) == ["fresh.mp4"])
        #expect(await backend.calls == [readyCall, readyCall])
    }

    @Test @MainActor func oneTapPlaySkipsTheFileThatOutgrewTheSavedLimit() async throws {
        let first = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "First cached copy",
            quality: .unknown, cached: true)
        let second = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Second cached copy",
            quality: .hd720p, cached: true)
        let backend = ManualSourceBackend(holdsFirstReadyLink: true, rows: [first, second], returnsLargeFirstFile: true)
        let (model, settings) = try await makeModelWithSettings(backend)
        let request = Task { await model.resolvePrimaryPlaybackSource() }
        defer { request.cancel(); Task { await backend.releaseReadyLink() } }
        try await waitUntil { await backend.hasHeldReadyLink }
        var limits = SourceFilterOptions.default
        limits.dataSaverEnabled = true
        try await settings.saveSourceFilterOptions(limits)
        await backend.releaseReadyLink()
        let result = await request.value
        guard case .instant(let stream, _) = result else { Issue.record("A ready alternate was not found"); return }
        #expect(stream.quality == .hd720p && stream.fileName == "fresh.mp4")
        #expect(model.streams.map(\.fileName) == ["fresh.mp4"])
        #expect(await backend.calls == [.ready, .ready])
    }

    @MainActor private func waitUntil(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await condition())
    }

    @Test @MainActor func anUnconfirmedLocalSourceNeverEntersWaitWithoutTheExplicitChoice() async throws {
        let backend = ManualSourceBackend()
        let model = try await makeModel(backend)
        let source = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Unconfirmed")
        let action = SourceRowPolicy.primaryPlayAction(for: source)
        #expect(action == .playIfReady)
        #expect(await model.resolveStream(torrent: source, intent: action.intent) == nil)
        var refreshed = source
        refreshed.cacheAvailability = .notCached
        model.torrentSearch.results = [refreshed]
        await model.retryLastFailedOperation(apiKey: "")
        #expect(await backend.calls == [.ready, .ready])
        #expect(await model.resolveStream(torrent: refreshed, intent: .waitForTransfer)?.fileName == "wait.mp4")
        #expect(await backend.calls == [.ready, .ready, .wait])
    }

    @Test @MainActor func aServerOwnedUnconfirmedSourceCannotUseTheNonWaitingAction() async throws {
        let backend = ManualSourceBackend()
        let model = try await makeModel(backend)
        var source = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Server source")
        source.resolutionAuthority = .yawfStream
        #expect(await model.resolveStream(torrent: source, intent: .readyOnly) == nil)
        #expect(await backend.calls.isEmpty)
        let action = SourceRowPolicy.primaryPlayAction(for: source)
        #expect(action == .waitAndPlay)
        #expect(await model.resolveStream(torrent: source, intent: action.intent)?.fileName == "server.mp4")
        #expect(await backend.calls == [.server])
    }

    @Test @MainActor func aStaleReadyServerSourceNeverFallsBackToWaitingUnlessChosen() async throws {
        let backend = ManualSourceBackend()
        let model = try await makeModel(backend)
        var source = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Server source", cached: true)
        source.resolutionAuthority = .yawfStream
        let action = SourceRowPolicy.primaryPlayAction(for: source)
        #expect(action == .play)
        #expect(await model.resolveStream(torrent: source, intent: action.intent) == nil)
        await model.retryLastFailedOperation(apiKey: "")
        #expect(await backend.calls == [.serverReady, .serverReady])
        #expect(await model.resolveStream(torrent: source, intent: .waitForTransfer)?.fileName == "server.mp4")
        #expect(await backend.calls == [.serverReady, .serverReady, .server])
    }

    @Test(arguments: [false, true], [false, true])
    @MainActor func aDeniedReadyLinkLosesOnlyItsOwnReadyClaim(server: Bool, explicitlyNotReady: Bool) async throws {
        var source = Fixtures.torrent(hash: String(repeating: "c", count: 40), title: "Claimed ready copy", cached: true)
        source.cachedOnService = DebridServiceType.torBox.rawValue
        if server { source.resolutionAuthority = .yawfStream }
        var other = Fixtures.torrent(hash: String(repeating: "d", count: 40), title: "Another ready copy", cached: true)
        other.cachedOnService = DebridServiceType.realDebrid.rawValue
        let backend = ManualSourceBackend(rows: [source, other],
            readyFailure: explicitlyNotReady ? .fileNotReady("Fixture misses ready link") : .rateLimited)
        let model = try await makeModel(backend)
        await model.searchTorrents()
        let state = model.torrentSearch
        state.beginPickerPresentation()
        let initial = state.results
        try #require(initial.count == 2)
        let selected = try #require(initial.first(where: { $0.infoHash == source.infoHash }))
        let otherID = try #require(initial.first(where: { $0.infoHash == other.infoHash })).id

        let result = await model.resolveManualPlaybackSource(torrent: selected, intent: .readyOnly)
        guard case .failed = result else { Issue.record("The refused link opened a player route"); return }
        #expect(state.results.count == (explicitlyNotReady ? 1 : 2))
        #expect(state.results.contains { $0.id == otherID })
        #expect(model.streams.isEmpty)
        #expect(await backend.calls == [server ? .serverReady : .ready])
        state.setPickerScope(readyOnly: false)
        let retained = try #require(state.results.first(where: { $0.id == selected.id }))
        #expect(retained.cacheAvailability == (explicitlyNotReady ? .unknown : .cached))
        if explicitlyNotReady && !server {
            #expect(model.unconfirmedSourceAvailabilityCount == 1)
            #expect(SourceRowPolicy.primaryPlayAction(for: retained) == .playIfReady)
        }
        await model.retryLastFailedOperation(apiKey: "")
        #expect(await backend.calls == (server ? [.serverReady, .serverReady] : [.ready, .ready]))
    }

    @Test(arguments: [false, true])
    @MainActor func cachedBadgeCannotAuthorizeAWaitUnderInstantOnly(server: Bool) async throws {
        var source = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Cached", cached: true)
        var transfer = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Not ready")
        transfer.cacheAvailability = .notCached
        if server {
            source.resolutionAuthority = .yawfStream
            transfer.resolutionAuthority = .yawfStream
        }
        let backend = ManualSourceBackend(rows: [source, transfer])
        let (model, settings) = try await makeModelWithSettings(backend)
        defer { model.cancelInFlightWork() }
        var limits = SourceFilterOptions.default
        limits.instantStreamsOnly = true
        limits.hideConfirmedDownloads = false
        try await settings.saveSourceFilterOptions(limits)
        await model.searchTorrents()
        let state = model.torrentSearch
        state.beginPickerPresentation()
        let cached = try #require(state.detailPickerRows.first { $0.id == source.id })
        guard case .failed = await model.resolveManualPlaybackSource(torrent: cached, intent: .waitForTransfer)
        else { Issue.record("A ready badge started a transfer"); return }
        #expect(await backend.calls.isEmpty)

        let owner = UUID()
        state.chooseVersionScope(readyOnly: false, owner: owner)
        let waiting = try #require(state.detailPickerRows.first { $0.id == transfer.id })
        let choice = try #require(state.manualChoice(for: waiting))
        #expect(state.manualChoice(for: cached) == nil)
        #expect(!state.admitsRelease(cached, limits: limits, choice: choice, intent: .waitForTransfer))
        guard case .ready = await model.resolveManualPlaybackSource(torrent: waiting, intent: .waitForTransfer, choice: choice)
        else { Issue.record("A deliberate All Versions choice was blocked"); return }
        state.endVersionVisit(owner: owner)
        #expect(!state.admitsRelease(waiting, limits: limits, choice: choice, intent: .waitForTransfer))
        #expect(await backend.calls == [server ? .server : .wait])
    }

    @Test(arguments: ["cancel", "filter", "provider", "route", "episode", "timeout"])
    @MainActor func failedLinkOffersOnlyTheDisplayedReadyAlternative(change: String) async throws {
        var first = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Extended", cached: true)
        first.cachedOnService = DebridServiceType.torBox.rawValue
        var other = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Theatrical", cached: true)
        other.cachedOnService = DebridServiceType.realDebrid.rawValue
        let held = change == "timeout"
        let backend = ManualSourceBackend(holdsFirstReadyLink: held, rows: [first, other], readyFailure: .rateLimited)
        let model = try await makeModel(backend)
        defer { model.cancelInFlightWork(); Task { await backend.releaseReadyLink() } }
        let key = "tt2345612"
        model.mediaItem = MediaItem(id: key, type: .series, title: "Fixture")
        model.selectedSeason = 2
        model.selectEpisode(Episode(id: "six", mediaId: key, seasonNumber: 2, episodeNumber: 6))
        await model.searchTorrents()
        let state = model.torrentSearch
        let context = SourcePickerPlaybackContext.expandedEpisode
        state.setPickerPlaybackRoute(context.retainedReadyRoute, context: context)
        state.beginPickerPresentation()
        let selected = try #require(state.detailPickerRows.first { $0.id == first.id })
        let alternate = try #require(state.detailPickerRows.first { $0.id == other.id })
        #expect(model.readyAlternative(after: selected.id, context: context) == nil)
        let result = await model.resolveManualPlaybackSource(torrent: selected, intent: .readyOnly,
            readyLinkBudget: held ? .milliseconds(350) : .seconds(10))
        switch result {
        case .failed: #expect(!held)
        case .readyLinkTimedOut: #expect(held)
        default: Issue.record("Expected a rejected link"); return
        }
        #expect(model.readyAlternative(after: alternate.id, context: context) == nil)
        var choices: [TorrentResult.ID] = []
        let section = DetailTorrentsSection(viewModel: model, mediaType: .series, streamResultsAnchor: "versions",
            isPlayerOpening: .constant(false), playerOpeningError: .constant("Link unavailable"),
            openingTorrentID: selected.id, openingTorrentAction: .play, playbackContext: context,
            onPlayTorrent: { row, action in
                #expect(action == .play)
                choices.append(row.id)
            })
        let offer = try #require(section.alternative(for: selected, context: context))
        #expect(offer.version == alternate)
        #expect(choices.isEmpty)
        offer.select()
        #expect(choices == [alternate.id])
        switch change {
        case "filter": state.setReleaseSearchText("Extended")
        case "provider":
            var changed = alternate
            changed.cachedOnService = DebridServiceType.torBox.rawValue
            #expect(changed.id == alternate.id)
            state.setSearchResults([selected, changed], initialBatchSize: 4)
        case "route": state.setPickerPlaybackRoute(nil, context: .playerEpisode)
        case "episode": model.selectEpisode(Episode(id: "seven", mediaId: key, seasonNumber: 2, episodeNumber: 7))
        default: model.cancelManualSourceResolution()
        }
        offer.select()
        #expect(choices == [alternate.id])
        #expect(await backend.calls == [.ready])
    }

    @Test @MainActor func onlyDifferentVisibleAndPlayableLinksAreSuggested() throws {
        let state = TorrentSearchState()
        state.beginPickerPresentation()
        let native = ReadyPlaybackModePolicy(mode: .apple, allowsExternalPlayback: false)
        let first = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Original", cached: true)
        let mirror = Fixtures.torrent(hash: first.infoHash, title: "Mirror", cached: true, indexerName: "Other")
        let unchecked = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Unknown")
        var transfer = Fixtures.torrent(hash: String(repeating: "c", count: 40), title: "Wait")
        transfer.cacheAvailability = .notCached
        let other = Fixtures.torrent(hash: String(repeating: "d", count: 40), title: "Alternate", cached: true)
        state.setSearchResults([first, mirror, unchecked, transfer, other], initialBatchSize: 1)
        state.setPickerPlaybackRoute(native, context: .title)
        state.setPickerScope(readyOnly: false)
        try #require(state.detailPickerRows.map(\.id) == [first.id])
        #expect(state.readyAlternative(after: first.id, context: .title) == nil)
        try #require(state.revealMoreResults(batchSize: 10))
        #expect(state.readyAlternative(after: first.id, context: .title)?.id == other.id)
        state.recordResolvedReadyRejection(for: other, resolved: Fixtures.stream(fileName: "resolved.avi"), mode: .apple)
        #expect(state.readyAlternative(after: first.id, context: .title) == nil)
        state.setPickerPlaybackRoute(nil, context: .title)
        #expect(state.readyAlternative(after: first.id, context: .title) == nil)
    }

    @MainActor private func makeModel(_ backend: ManualSourceBackend) async throws -> DetailViewModel {
        try await makeModelWithSettings(backend).0
    }

    @MainActor private func makeModelWithSettings(_ backend: ManualSourceBackend) async throws -> (DetailViewModel, SettingsManager) {
        let database = try DatabaseManager(inMemoryNamed: "source-intent-\(UUID().uuidString)")
        try await database.migrate()
        let keys = TestSecretStore()
        let settings = SettingsManager(database: database, secretStore: keys)
        let app = AppState(database: database, secretStore: keys, settingsManager: settings)
        let model = DetailViewModel(appState: app, indexerManager: backend, debridManager: backend,
                                    yawfStreamProvider: backend, downloadManager: StubDownloadManager())
        model.mediaItem = MediaItem(id: "tt2345612", type: .movie, title: "Fixture")
        return (model, settings)
    }
}

private actor ManualSourceBackend: DetailIndexerManaging, DetailDebridManaging, DetailYAWFStreamProviding {
    enum Call: Equatable, Sendable { case ready, wait, serverReady, server }
    private(set) var calls: [Call] = []
    private let holdsFirstReadyLink: Bool
    private let rows: [TorrentResult]
    private let readyFailure: DebridError
    private let returnsLargeFirstFile: Bool
    private let holdsTransfer: Bool
    private var transfer: CheckedContinuation<Void, Never>?
    private var didReleaseTransfer = false
    private var readyLink: CheckedContinuation<Void, Never>?
    private var isReleased = false
    private(set) var didDeliverHeldLink = false
    var hasHeldReadyLink: Bool { readyLink != nil }
    var hasHeldTransfer: Bool { transfer != nil }

    init(holdsFirstReadyLink: Bool = false, rows: [TorrentResult] = [],
         readyFailure: DebridError = .fileNotReady("Fixture has no ready copy."), returnsLargeFirstFile: Bool = false,
         holdsTransfer: Bool = false) {
        self.holdsFirstReadyLink = holdsFirstReadyLink
        self.rows = rows
        self.readyFailure = readyFailure
        self.returnsLargeFirstFile = returnsLargeFirstFile
        self.holdsTransfer = holdsTransfer
    }

    func releaseReadyLink() {
        isReleased = true
        readyLink?.resume()
        readyLink = nil
    }
    func releaseTransfer() {
        didReleaseTransfer = true
        transfer?.resume()
        transfer = nil
    }
    func initialize() async throws {}
    func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
        rows.filter { $0.resolutionAuthority == .localDebrid }
    }
    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] { [] }
    func checkCacheAcrossServices(hashes: [String]) async throws -> PlaybackSourceCacheResults { [:] }

    func resolveInstantStream(hash: String, preferredService: DebridServiceType?, magnetURI: String?,
                              seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        try await ready(.ready)
    }

    func resolveStream(hash: String, preferredService: DebridServiceType?, magnetURI: String?,
                       seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        calls.append(.wait)
        if holdsTransfer && !didReleaseTransfer { await withCheckedContinuation { transfer = $0 } }
        return Fixtures.stream(url: "https://8.8.8.8/wait.mp4", fileName: "wait.mp4")
    }

    func search(imdbID: String, type: MediaType, season: Int?, episode: Int?, title: String?, year: Int?) async throws -> [TorrentResult] {
        rows.filter { $0.resolutionAuthority == .yawfStream }
    }

    func resolveStream(infoHash: String, preferredService: DebridServiceType?, mediaID: String?, mediaType: MediaType?,
                       seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        calls.append(.server)
        if holdsTransfer && !didReleaseTransfer { await withCheckedContinuation { transfer = $0 } }
        return Fixtures.stream(url: "https://8.8.8.8/server.mp4", fileName: "server.mp4")
    }

    func resolveReadyStream(infoHash: String, preferredService: DebridServiceType?, mediaID: String?, mediaType: MediaType?,
                            seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        try await ready(.serverReady)
    }

    private func ready(_ kind: Call) async throws -> StreamInfo {
        calls.append(kind)
        guard holdsFirstReadyLink else { throw readyFailure }
        if calls.count == 1 {
            if !isReleased { await withCheckedContinuation { readyLink = $0 } }
            didDeliverHeldLink = true
            return Fixtures.stream(url: "https://8.8.8.8/old.mp4", quality: returnsLargeFirstFile ? .uhd4k : .hd1080p,
                fileName: "old.mp4", sizeBytes: returnsLargeFirstFile ? 9_000_000_000 : 1_000)
        }
        return Fixtures.stream(url: "https://8.8.8.8/fresh.mp4", quality: returnsLargeFirstFile ? .hd720p : .hd1080p,
            fileName: "fresh.mp4")
    }
}
