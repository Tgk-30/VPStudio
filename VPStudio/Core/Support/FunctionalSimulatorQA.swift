#if DEBUG && targetEnvironment(simulator)
import Foundation
import Observation
import os
import QuartzCore
import SwiftUI

/// Opt-in backend for exercising real navigation and persistence, not preview-only screens.
/// Excluded from device and Release builds; never uses an account or a live metadata API.
enum FunctionalSimulatorQA {
    @MainActor private static var claimedActions = Set<String>()
    @MainActor private static var browserBeforePlayback: (model: ObjectIdentifier, ids: [String], page: Int, anchor: String?)?
    @MainActor private static var browserReturnTask: Task<Void, Never>?
    @MainActor private static var discoverReturnTask: Task<Void, Never>?
    @MainActor @Observable final class SearchScrollRoundTripState {
        var generation = 0
    }
    @MainActor static let searchScrollRoundTripState = SearchScrollRoundTripState()
    @MainActor private static var completedBeforeScrollProbe = false
    @MainActor private static var viewportSampleReady = false
    @MainActor private static var viewportMountCount = 0
    @MainActor private static var scrollProbeIDs: [String] = []
    @MainActor private static var scrollOffset: CGFloat = 0
    @MainActor private static var scrollHorizontalOffset: CGFloat = 0
    @MainActor private static var searchViewportFrame: CGRect = .zero
    @MainActor private static var measuringScroll = false
    @MainActor private static var scrollGeometryChanges = 0
    @MainActor private static var scrollMinimum: CGFloat = 0
    @MainActor private static var scrollMaximum: CGFloat = 0
    @MainActor private static var firstScrollControlOffset: CGFloat?
    @MainActor private static var searchReadyAfterCloseAt: CFTimeInterval?

    private static let measuresSearchScrollRoundTrip: Bool = {
        isEnabled && ProcessInfo.processInfo.environment["VPSTUDIO_QA_SEARCH_SCROLL_ROUNDTRIP"] == "1"
    }()

    private static let measuresSearchDisplayLink = measuresSearchScrollRoundTrip
        && ProcessInfo.processInfo.environment["VPSTUDIO_QA_SEARCH_SCROLL_CADENCE"] == "1"
        && Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true

    private static let measuresSearchFirstReturnScroll = measuresSearchDisplayLink
        && ProcessInfo.processInfo.environment["VPSTUDIO_QA_SEARCH_FIRST_RETURN_SCROLL"] == "1"

    static let tracesSearchViewportLifecycle = measuresSearchFirstReturnScroll
        && ProcessInfo.processInfo.environment["VPSTUDIO_QA_SEARCH_VIEWPORT_LIFECYCLE"] == "1"

    @MainActor
    static func traceSearchViewportLifecycle(_ event: String, detail: String) {
        guard tracesSearchViewportLifecycle else { return }
        let generation = searchScrollRoundTripState.generation
        Logger(subsystem: "com.tgk30.VPStudio", category: "FunctionalSimulatorQA")
            .info("QA viewport lifecycle event=\(event, privacy: .public) generation=\(generation) \(detail, privacy: .public)")
    }

    enum SearchRestoreGeometryProbe: String { case immediate, hold, omit }

    static let capturesUnmovedSearchReturn = measuresSearchFirstReturnScroll
        && ProcessInfo.processInfo.environment["VPSTUDIO_QA_SEARCH_RESTORE_CAPTURE"] == "1"

    static let searchRestoreGeometryProbe: SearchRestoreGeometryProbe? = {
        guard measuresSearchFirstReturnScroll,
              let value = ProcessInfo.processInfo.environment["VPSTUDIO_QA_SEARCH_RESTORE_GEOMETRY"] else { return nil }
        guard let probe = SearchRestoreGeometryProbe(rawValue: value),
              probe != .omit || capturesUnmovedSearchReturn else { return nil }
        return probe
    }()

    static func traceSearchRestoreGeometry(_ event: String, offset: CGFloat = -1) {
        guard let probe = searchRestoreGeometryProbe else { return }
        let mode = probe.rawValue
        Logger(subsystem: "com.tgk30.VPStudio", category: "FunctionalSimulatorQA")
            .info("search restore geometry mode=\(mode, privacy: .public) event=\(event, privacy: .public) offset=\(offset)")
    }

    private static let verifiesSearchViewportRoundTrip =
        ProcessInfo.processInfo.environment["VPSTUDIO_QA_SEARCH_VIEWPORT_ROUNDTRIP"] == "1"

    static let verifiesSearchPageRecovery =
        isEnabled && ProcessInfo.processInfo.environment["VPSTUDIO_QA_CATALOG_SCENARIO"] == "search-page-error-once"

    static let verifiesCastPlaybackReturn = isEnabled
        && ProcessInfo.processInfo.environment["VPSTUDIO_QA_CATALOG_SCENARIO"] == "cast-playback-return"
        && Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietCastQA.") == true

    static let castPlaybackTitleID = "movie-omdb-tt15398776"

    /// The performance bench presses a cast member and Back itself: every fixture film has
    /// a cast, each with a filmography. Nothing opens or plays on its own.
    static let showsFixtureCast = isEnabled
        && ProcessInfo.processInfo.environment["VPSTUDIO_QA_FIXTURE_CAST"] == "1"

    static let verifiesFilmographyRefinement = verifiesCastPlaybackReturn
        && ProcessInfo.processInfo.environment["VPSTUDIO_QA_FILMOGRAPHY_REFINEMENT"] == "1"

    static let featuredContinuationTitleID = "series-omdb-tt9786173"
    static let featuredContinuationMode: String? = {
        guard isEnabled, Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietFeaturedQA.") == true,
              let mode = ProcessInfo.processInfo.environment["VPSTUDIO_QA_FEATURED_CONTINUATION"],
              mode == "resume" || mode == "inspect" || mode == "next" else { return nil }
        return mode
    }()

    static var checksFullFeaturedLineup: Bool {
        featuredContinuationMode == "inspect"
            && ProcessInfo.processInfo.environment["VPSTUDIO_QA_FEATURED_FULL_LINEUP"] == "1"
    }

    @MainActor
    static func claimFeaturedContinuation() -> Bool {
        featuredContinuationMode != nil && claimedActions.insert("featured-continuation").inserted
    }

    @MainActor
    static func claimPlayerOutputStage(_ stage: String) -> Bool {
        isEnabled && Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietVolumeQA.") == true
            && claimedActions.insert("player-output-\(stage)").inserted
    }

    static let verifiesSpellingSuggestion = isEnabled
        && ProcessInfo.processInfo.environment["VPSTUDIO_QA_CATALOG_SCENARIO"] == "search-spelling"
        && Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true

    static let verifiesCloudPlaybackReturn = isEnabled
        && ProcessInfo.processInfo.environment["VPSTUDIO_QA_CLOUD_PLAYBACK_RETURN"] == "1"
        && Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietCloudQA.") == true
    static let cloudPlaybackAccount = DebridCloudTransferAccount(config: DebridConfig(
        id: "quiet-cloud-playback-account", serviceType: .torBox, apiTokenRef: ""
    ))

    @MainActor
    static func claimCloudPlaybackReturn(_ stage: String) -> Bool {
        verifiesCloudPlaybackReturn && claimedActions.insert("cloud-playback-\(stage)").inserted
    }

    @MainActor
    static func claimCastPlaybackAction(_ action: String) -> Bool {
        verifiesCastPlaybackReturn && claimedActions.insert("cast-playback-\(action)").inserted
    }

    struct SearchScrollProbeModifier: ViewModifier {
        func body(content: Content) -> some View {
            if measuresSearchScrollRoundTrip || verifiesSearchViewportRoundTrip || verifiesSearchPageRecovery {
                content.onScrollGeometryChange(for: CGPoint.self) { geometry in
                    geometry.contentOffset
                } action: { _, point in
                    let offset = point.y
                    guard offset.isFinite, point.x.isFinite else { return }
                    scrollHorizontalOffset = point.x
                    if measuringScroll, abs(offset - scrollOffset) > 1 {
                        scrollGeometryChanges += 1
                        scrollMinimum = min(scrollMinimum, offset)
                        scrollMaximum = max(scrollMaximum, offset)
                    }
                    scrollOffset = offset
                }
                .onGeometryChange(for: CGRect.self) { proxy in
                    verifiesSearchPageRecovery ? proxy.frame(in: .global) : .zero
                } action: { frame in
                    searchViewportFrame = frame
                }
                .onAppear { viewportMountCount += 1 }
            } else {
                content
            }
        }
    }

    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["VPSTUDIO_QA_FUNCTIONAL_FIXTURE"] == "1"
    }

    static let usesDistinctSearchArtwork = measuresSearchDisplayLink
        && ProcessInfo.processInfo.environment["VPSTUDIO_QA_ARTWORK_FIXTURES"] == "1"
        && ProcessInfo.processInfo.environment["VPSTUDIO_QA_SEARCH_DISTINCT_ARTWORK"] == "1"

    /// Byte fixture for the isolated simulator bundle only. The normal URL
    /// allowlist, request identity, decode budget and SwiftUI phases still run.
    static func localArtworkFixture(for url: URL) throws -> Data? {
        guard isEnabled, ProcessInfo.processInfo.environment["VPSTUDIO_QA_ARTWORK_FIXTURES"] == "1",
              Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true
                || featuredContinuationMode != nil,
              url.scheme == "https", url.host == "image.tmdb.org",
              url.lastPathComponent.hasPrefix("vpstudio-qa-artwork-"),
              url.lastPathComponent.hasSuffix(".jpg"),
              url.lastPathComponent.utf8.allSatisfy({
                  $0 == 45 || $0 == 46 || (48...57).contains($0) || (97...122).contains($0)
              })
        else { return nil }
        let name = url.lastPathComponent
        let folder = URL.documentsDirectory.appending(path: "QA/Artwork", directoryHint: .isDirectory)
        let file = folder.appending(path: name)
        let logger = Logger(subsystem: "com.tgk30.VPStudio", category: "qa.artwork")
        guard let handle = try? FileHandle(forReadingFrom: file) else {
            logger.info("QA-ARTWORK missing fixture \(name, privacy: .public)")
            throw URLError(.fileDoesNotExist)
        }
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: HTTPResponseBudget.artwork + 1),
              !data.isEmpty, data.count <= HTTPResponseBudget.artwork else { throw SecureArtworkLoadingError.invalidResponse }
        logger.info("QA-ARTWORK read fixture \(name, privacy: .public) bytes=\(data.count)")
        return data
    }

    static let deviceCatalogFixtureTitleID = "series-omdb-tt9912001"
    static var deviceCatalogFixtureDownloadID: String {
        ProcessInfo.processInfo.environment["VPSTUDIO_QA_DEVICE_CATALOG_EPISODE"] == "next"
            ? "qa-device-catalog-next" : "qa-device-catalog-primary"
    }

    static var deviceCatalogPlaybackIntent: DeviceCatalogPlaybackIntent? {
        guard isEnabled else { return nil }
        switch ProcessInfo.processInfo.environment["VPSTUDIO_QA_DEVICE_CATALOG_PLAYBACK"] {
        case "play": return .play
        case "resume": return .resume
        default: return nil
        }
    }

    @MainActor
    static func claimDeviceCatalogStage(_ stage: String) -> Bool {
        deviceCatalogPlaybackIntent != nil && claimedActions.insert("device-catalog-\(stage)").inserted
    }

    @MainActor
    static func claimSearchEntryRoute(_ route: String) -> Bool {
        isEnabled && ["local", "metadata"].contains(route) && claimedActions.insert("search-entry").inserted
    }

    static let injectsAVWaitingTick = isEnabled
        && ProcessInfo.processInfo.environment["VPSTUDIO_QA_AV_WAITING_TICK"] == "1"

    static let suppressesNativeFrameProbe = isEnabled
        && ProcessInfo.processInfo.environment["VPSTUDIO_QA_NATIVE_FRAME_PROBE_GAP"] == "1"

    static let environmentReadRecoveryAssetID: String? = {
        guard isEnabled, let value = ProcessInfo.processInfo.environment["VPSTUDIO_QA_ENVIRONMENT_READ_RECOVERY_ID"],
              UUID(uuidString: value) != nil else { return nil }
        return value
    }()
    private static let environmentReadsBlocked = OSAllocatedUnfairLock(initialState: true)

    static func shouldBlockEnvironmentRead(for assetID: String) -> Bool {
        assetID == environmentReadRecoveryAssetID && environmentReadsBlocked.withLock { $0 }
    }

    @MainActor
    static func claimEnvironmentReadRecovery() -> Bool {
        environmentReadRecoveryAssetID != nil && claimedActions.insert("environment-read-recovery").inserted
    }

    static func restoreEnvironmentReads() {
        environmentReadsBlocked.withLock { $0 = false }
    }

    static var verifiesDiscoverReturn: Bool {
        isEnabled && ProcessInfo.processInfo.environment["VPSTUDIO_QA_DISCOVER_PLAYBACK_RETURN"] == "1"
    }

    struct DiscoverShelfPositionProbe: ViewModifier {
        static let viewportSpace = "vpstudio.discover.fixture.viewport"
        let isPopularShelf: Bool

        func body(content: Content) -> some View {
            if verifiesDiscoverReturn, isPopularShelf {
                content.onGeometryChange(for: Int?.self) { proxy in
                    let top = proxy.frame(in: .named(Self.viewportSpace)).minY
                    return top.isFinite && abs(top) < 100_000 ? Int(top.rounded()) : nil
                } action: { _, top in
                    guard let top else { return }
                    PlaybackTrace.emit("QA Discover Popular heading top=\(top)")
                }
            } else {
                content
            }
        }
    }

    @MainActor
    static func exerciseDiscoverPlaybackReturn(appState: AppState, viewModel: DiscoverViewModel,
                                               openFixture: () -> Bool) async {
        guard verifiesDiscoverReturn, QARuntimeOptions.autoPlaySample,
              QARuntimeOptions.sampleURL?.isFileURL == true,
              claimedActions.insert("discover-playback-return").inserted else { return }
        let logger = Logger(subsystem: "com.tgk30.VPStudio", category: "FunctionalSimulatorQA")
        for _ in 0..<120 {
            guard !Task.isCancelled else { return }
            if viewModel.hasCompletedInitialLoad, !viewModel.popularMovies.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard !Task.isCancelled, viewModel.hasCompletedInitialLoad else {
            logger.error("QA Discover return: catalog never loaded")
            return
        }
        let before = viewModel.popularMovies.map(\.id)
        try? await Task.sleep(for: .seconds(2))
        guard !Task.isCancelled, !before.isEmpty, openFixture() else {
            logger.error("QA Discover return: no visible Popular shelf fixture")
            return
        }
        logger.info("QA Discover return: opened Popular shelf detail, count=\(before.count)")
        discoverReturnTask = Task { @MainActor in
            defer { discoverReturnTask = nil }
            for _ in 0..<400 {
                if appState.activePlayerSession != nil { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard appState.activePlayerSession != nil else {
                logger.error("QA Discover return: player never opened")
                return
            }
            for _ in 0..<2300 {
                if appState.activePlayerSession == nil, !appState.isMainWindowSuppressedForPlayer { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard appState.activePlayerSession == nil, !appState.isMainWindowSuppressedForPlayer else {
                logger.error("QA Discover return: player never closed")
                return
            }
            try? await Task.sleep(for: .seconds(2))
            let retained = appState.discoverViewModel === viewModel && viewModel.popularMovies.map(\.id) == before
            appState.discoverDetailRoute = nil
            logger.info("QA Discover return: browser restored, retained=\(retained), count=\(viewModel.popularMovies.count)")
        }
    }

    @MainActor
    static func exerciseContinueWatching(
        appState: AppState, viewModel: DiscoverViewModel, resume: (MediaPreview) -> Void
    ) async {
        guard isEnabled,
              let id = ProcessInfo.processInfo.environment["VPSTUDIO_QA_DISCOVER_RESUME_HISTORY_ID"],
              !claimedActions.contains("discover-continue-watching") else { return }
        let logger = Logger(subsystem: "com.tgk30.VPStudio", category: "FunctionalSimulatorQA")
        for _ in 0..<160 {
            guard !Task.isCancelled, appState.selectedTab == .discover else { return }
            if let row = viewModel.continueWatching.first(where: { $0.history.id == id }),
               let checkpoint = WatchProgressResumePolicy.resumeTime(for: row.history) {
                logger.info("QA-CONTINUE shelf ready episode=\(row.preview.episodeId ?? "none") checkpoint=\(checkpoint)")
                try? await Task.sleep(for: .seconds(9))
                guard !Task.isCancelled, appState.selectedTab == .discover, appState.activePlayerSession == nil,
                      viewModel.continueWatching.contains(where: { $0.history == row.history }),
                      claimedActions.insert("discover-continue-watching").inserted else { return }
                logger.info("QA-CONTINUE invoking production Resume")
                resume(row.preview)
                return
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        logger.error("QA-CONTINUE expected checkpoint did not reach the shelf")
    }

    /// Free-OMDb detail loading has a legacy factory path separate from browse.
    /// Keep the complete opt-in journey on the fixture without replacing an
    /// explicitly injected test provider or changing device/Release behavior.
    static func detailMetadataProvider(configuration: MetadataProviderConfiguration, hasInjectedLegacyFactory: Bool,
                                       enabled: Bool = isEnabled) -> (any DetailMetadataProviding)? {
        guard enabled, !hasInjectedLegacyFactory else { return nil }
        return CachingDetailMetadataProvider(wrapping: FunctionalQAMetadataProvider(), configuration: configuration)
    }

    static func recordDetailBack() {
        guard isEnabled else { return }
        Logger(subsystem: "com.tgk30.VPStudio", category: "qa.detail")
            .info("QA-DETAIL back action activated")
    }

    @MainActor
    static func claimSeriesDetailAction(_ action: String) -> Bool {
        isEnabled && ["episodes", "sources", "play", "guide-sources", "guide-resume", "library-refresh", "play-source-panel", "close-source-panel", "featured-cancel-open", "source-scopes"].contains(action)
            && claimedActions.insert("series-detail-\(action)").inserted
    }

    @MainActor
    static func claimLibraryHistoryAction(_ action: String) -> Bool {
        isEnabled && ["resume", "resumeDetails", "confirm-remove", "cancel-remove", "details"].contains(action)
            && claimedActions.insert("library-history-\(action)").inserted
    }

    @MainActor
    static func claimLibrarySearchProbe() -> Bool {
        isEnabled && claimedActions.insert("local-library-search").inserted
    }

    static let verifiesSavedSourceRefusal = isEnabled
        && ProcessInfo.processInfo.environment["VPSTUDIO_QA_HISTORY_SOURCE_REFUSAL"] == "1"
        && Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true

    static func rejectsSavedSource(for context: StreamRecoveryContext) -> Bool {
        verifiesSavedSourceRefusal && context.infoHash == "owned-library-history-s02e04"
            && context.seasonNumber == 2 && context.episodeNumber == 4
    }

    // A real Continue Watching row needs a valid ready-transfer identity. Accept
    // only the owned S2 E4 fixture and construct the origin, never parse a URL.
    static func rangeHistoryStream(for context: StreamRecoveryContext, environment: [String: String]) -> StreamInfo? {
        guard environment["VPSTUDIO_QA_FUNCTIONAL_FIXTURE"] == "1",
              environment["VPSTUDIO_QA_LOCAL_HTTP_MEDIA"] == "1",
              let raw = environment["VPSTUDIO_QA_PARITY_RANGE_PORT"],
              let port = UInt16(raw), port > 1024, String(port) == raw,
              let sentinel = StreamRecoveryContext(infoHash: String(repeating: "b", count: 40),
                  seasonNumber: 2, episodeNumber: 4, mediaID: "series-omdb-tt11280740", mediaType: .series,
                  torrentId: "42", resolvedDebridService: "torbox",
                  resolvedFileName: "Long.S02E04.h264.mkv", resolvedFileSizeBytes: 20_717_458),
              context == sentinel,
              let url = URL(string: "http://127.0.0.1:\(port)/compatibility") else { return nil }
        return localHTTPPlaybackFixture(StreamInfo(streamURL: url, quality: .hd720p,
            codec: .h264, audio: .unknown, source: .webDL, hdr: .sdr, fileName: "Long.S02E04.h264.mkv",
            sizeBytes: context.resolvedFileSizeBytes, debridService: "Simulator QA", recoveryContext: context),
            environment: environment)
    }

    static func libraryHistoryStream(for context: StreamRecoveryContext) -> StreamInfo? {
        if let range = rangeHistoryStream(for: context, environment: ProcessInfo.processInfo.environment) {
            return range
        }
        guard isEnabled,
              ProcessInfo.processInfo.environment["VPSTUDIO_QA_LIBRARY_HISTORY_ACTION"] == "resume",
              ProcessInfo.processInfo.environment["VPSTUDIO_QA_LOCAL_HTTP_MEDIA"] == "1",
              context.infoHash == "owned-library-history-s02e04", context.seasonNumber == 2,
              context.episodeNumber == 4,
              let url = QARuntimeOptions.sampleURLs.first, url.scheme == "http", url.host == "127.0.0.1",
              url.port != nil, url.path == "/native", url.query == nil, url.fragment == nil,
              url.user == nil, url.password == nil else { return nil }
        return localHTTPPlaybackFixture(StreamInfo(streamURL: url, quality: .hd720p,
            codec: .h264, audio: .aac, source: .webDL, hdr: .sdr, fileName: "fixture.S02E04.h264.mp4",
            sizeBytes: nil, debridService: "Simulator QA", recoveryContext: context))
    }

    @MainActor
    static func openInitialCollection(appState: AppState) {
        guard isEnabled,
              let raw = ProcessInfo.processInfo.environment["VPSTUDIO_QA_COLLECTION_KIND"],
              let kind = DiscoverCatalogKind(rawValue: raw),
              claimedActions.insert("initial-collection").inserted else { return }
        appState.discoverCollectionSelection = kind
    }

    static func localHTTPPlaybackFixture(_ stream: StreamInfo,
                                         environment: [String: String] = ProcessInfo.processInfo.environment) -> StreamInfo {
        guard environment["VPSTUDIO_QA_FUNCTIONAL_FIXTURE"] == "1",
              environment["VPSTUDIO_QA_LOCAL_HTTP_MEDIA"] == "1",
              stream.streamURL.scheme == "http", stream.streamURL.host == "127.0.0.1" else { return stream }
        // Exercise the existing same-origin configured-server path against the
        // task-owned range server. Never broadens production destination policy.
        return stream.markingTrustedConfiguredServerURL()
    }

    @MainActor
    static func exerciseBrowserPlaybackReturn(appState: AppState, viewModel: SearchViewModel) async {
        guard isEnabled,
              ProcessInfo.processInfo.environment["VPSTUDIO_QA_SEARCH_PLAYBACK_RETURN"] == "1"
                || measuresSearchScrollRoundTrip || verifiesSearchViewportRoundTrip else { return }
        let logger = Logger(subsystem: "com.tgk30.VPStudio", category: "FunctionalSimulatorQA")
        guard browserBeforePlayback == nil else { return }
        guard claimedActions.insert("browser-playback").inserted else { return }
        for _ in 0..<(measuresSearchScrollRoundTrip ? 1_200 : 200) {
            guard !Task.isCancelled else { return }
            if viewModel.results.count >= 96, !viewModel.isLoadingMore,
               !measuresSearchScrollRoundTrip || completedBeforeScrollProbe,
               !verifiesSearchViewportRoundTrip || viewportSampleReady { break }
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard viewModel.results.count >= 96, let item = viewModel.results.first,
              !measuresSearchScrollRoundTrip || completedBeforeScrollProbe,
              !verifiesSearchViewportRoundTrip || (viewportSampleReady && scrollOffset > 200) else { return }
        let beforeViewport = (offset: scrollOffset, x: scrollHorizontalOffset, mounts: viewportMountCount)
        if capturesUnmovedSearchReturn {
            traceSearchRestoreGeometry("pre-playback-viewport", offset: beforeViewport.offset)
            do { try await Task.sleep(for: .milliseconds(1800)) } catch { return }
            guard abs(scrollOffset - beforeViewport.offset) <= 2 else { return }
        }
        if verifiesSearchViewportRoundTrip {
            logger.info("viewport check before offset=\(beforeViewport.offset) x=\(beforeViewport.x) mounts=\(beforeViewport.mounts)")
            // Hold the measured scroll position for a simulator capture if requested.
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, abs(scrollOffset - beforeViewport.offset) <= 4 else { return }
        }
        browserBeforePlayback = (ObjectIdentifier(viewModel), viewModel.results.map(\.id), viewModel.currentPage, viewModel.visibleResultID)
        logger.info("browser opening playback count=\(viewModel.results.count) page=\(viewModel.currentPage) anchor=\(viewModel.visibleResultID ?? "none")")
        // Root-view tasks can be canceled or coalesced while its window is
        // suppressed. One bounded app-lifetime QA observer must see BOTH edges;
        // a nil session before playback starts is not a successful return.
        browserReturnTask = Task { @MainActor in
            defer { browserReturnTask = nil }
            for _ in 0..<400 {
                guard !Task.isCancelled else { return }
                if appState.activePlayerSession != nil { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard appState.activePlayerSession != nil else { logger.error("browser playback never started"); return }
            for _ in 0..<1_600 {
                guard !Task.isCancelled else { return }
                if appState.activePlayerSession == nil, !appState.isMainWindowSuppressedForPlayer { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard appState.activePlayerSession == nil, !appState.isMainWindowSuppressedForPlayer,
                  let before = browserBeforePlayback else { logger.error("browser playback did not close"); return }
            if !measuresSearchFirstReturnScroll {
                try? await Task.sleep(for: .seconds(2))
            }
            guard !Task.isCancelled else { return }
            let retained = before.model == ObjectIdentifier(viewModel)
                && Array(viewModel.results.prefix(before.ids.count).map(\.id)) == before.ids
                && viewModel.currentPage >= before.page
            logger.info("browser return retained=\(retained) count=\(viewModel.results.count) page=\(viewModel.currentPage) anchor=\(viewModel.visibleResultID ?? "none")")
            if measuresSearchScrollRoundTrip {
                guard retained else { logger.error("scroll probe rejected: browser workspace changed"); return }
                if tracesSearchViewportLifecycle {
                    traceSearchViewportLifecycle("return-request",
                        detail: "detail=\(appState.searchDetailSelection != nil) offset=\(scrollOffset)")
                }
                if measuresSearchFirstReturnScroll {
                    searchReadyAfterCloseAt = CACurrentMediaTime()
                    let previousOwner = viewModel.searchViewportOwnerForQA
                    appState.searchDetailSelection = nil
                    // Detail dismissal briefly mounts a grid whose task is
                    // cancelled by the visible viewport's attach transition.
                    // Start the probe only once the returned grid owns it.
                    let clock = ContinuousClock()
                    let deadline = clock.now + .seconds(2)
                    while viewModel.searchViewportOwnerForQA == nil || viewModel.searchViewportOwnerForQA == previousOwner {
                        guard !Task.isCancelled, appState.activePlayerSession == nil else { return }
                        guard clock.now < deadline else {
                            logger.error("scroll probe rejected: visible viewport did not reattach")
                            return
                        }
                        do { try await Task.sleep(for: .milliseconds(5)) } catch { return }
                    }
                    guard !Task.isCancelled, appState.activePlayerSession == nil else { return }
                    traceSearchViewportLifecycle("probe-return-viewport-ready", detail: "offset=\(scrollOffset)")
                    searchScrollRoundTripState.generation = 1
                } else {
                    searchScrollRoundTripState.generation = 1
                    appState.searchDetailSelection = nil
                }
                return
            }
            appState.searchDetailSelection = nil
            if verifiesSearchViewportRoundTrip {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                logger.info("viewport check after offset=\(scrollOffset) x=\(scrollHorizontalOffset) mounts=\(viewportMountCount) delta=\(abs(scrollOffset - beforeViewport.offset))")
                let bookmark = viewModel.searchViewportBookmark
                logger.info("viewport checkpoint after offset=\(bookmark?.offset ?? -1) textSize=\(bookmark?.layout.textSize ?? "none", privacy: .public)")
            }
            viewModel.loadMore()
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            logger.info("browser post-playback pagination count=\(viewModel.results.count) unique=\(Set(viewModel.results.map(\.id)).count) page=\(viewModel.currentPage)")
        }
        appState.searchDetailSelection = item
    }

    @MainActor
    static func exerciseSearchFilters(viewModel: SearchViewModel) async {
        guard isEnabled,
              ProcessInfo.processInfo.environment["VPSTUDIO_QA_FUNCTIONAL_FILTERS"] == "1",
              claimedActions.insert("filters").inserted else { return }
        try? await Task.sleep(for: .seconds(6))
        guard !Task.isCancelled else { return }
        viewModel.applyFilterDraft(SearchFilterDraft(sortOption: .ratingDesc, selectedYear: 2024))
        try? await Task.sleep(for: .seconds(3))
        let results = viewModel.results
        let valid = !results.isEmpty && results.allSatisfy { $0.year == 2024 }
        Logger(subsystem: "com.tgk30.VPStudio", category: "FunctionalSimulatorQA")
            .info("filter draft applied results=\(results.count) exactYearValid=\(valid)")
    }

    @MainActor
    static func exercisePlayerAction(
        engine: VPPlayerEngine,
        isActive: () -> Bool,
        skip: (PlayerSkipMarkerPolicy.Marker) -> Void,
        nextEpisode: () -> Void
    ) async {
        guard isEnabled,
              let action = ProcessInfo.processInfo.environment["VPSTUDIO_QA_PLAYER_FUNCTIONAL_ACTION"],
              ["skipIntro", "nextEpisode"].contains(action),
              claimedActions.insert("player-\(action)").inserted else { return }
        try? await Task.sleep(for: .seconds(16))
        guard !Task.isCancelled, isActive() else { return }
        let logger = Logger(subsystem: "com.tgk30.VPStudio", category: "FunctionalSimulatorQA")
        if action == "skipIntro" {
            guard let marker = engine.activeSkipMarker else {
                logger.error("functional skip failed: no active chapter marker")
                return
            }
            logger.info("functional skip before=\(engine.currentTime) target=\(marker.endTime)")
            skip(marker)
        } else {
            logger.info("functional next episode requested")
            nextEpisode()
        }
        try? await Task.sleep(for: .seconds(2))
        guard !Task.isCancelled, isActive() else { return }
        logger.info("functional action completed action=\(action) time=\(engine.currentTime)")
    }

    /// Drives the real lazy grid through scroll positions; cell appearance, not this
    /// helper, must trigger production pagination. This does not simulate gaze/pinch input.
    @MainActor
    static func scrollResults(viewModel: SearchViewModel, scrollTo: (String) -> Void) async {
        if verifiesSearchPageRecovery {
            guard claimedActions.insert("search-page-recovery").inserted else { return }
            await exerciseSearchPageRecovery(viewModel: viewModel, scrollTo: scrollTo)
            return
        }
        if measuresSearchScrollRoundTrip, searchScrollRoundTripState.generation == 1 {
            guard claimedActions.insert("grid-scroll-after").inserted else { return }
            if searchRestoreGeometryProbe != nil {
                // Leave the returning viewport alone until the observation
                // window ends in both arms. Don't count this as input latency.
                if capturesUnmovedSearchReturn {
                    traceSearchRestoreGeometry("pre-scroll-return-viewport", offset: scrollOffset)
                }
                do { try await Task.sleep(for: .milliseconds(capturesUnmovedSearchReturn ? 2300 : 420)) }
                catch {
                    traceSearchRestoreGeometry("scroll-task-cancelled-before-commands")
                    claimedActions.remove("grid-scroll-after")
                    return
                }
            }
            let measured = await measureSearchScroll(viewModel: viewModel, phase: "after", scrollTo: scrollTo)
            if measuresSearchFirstReturnScroll, measured, await moveToFirstScrollControlOrigin(scrollTo: scrollTo) {
                await measureSearchScroll(viewModel: viewModel, phase: "settled", scrollTo: scrollTo)
            }
            return
        }
        guard isEnabled,
              let raw = ProcessInfo.processInfo.environment["VPSTUDIO_QA_SEARCH_SCROLL_PAGES"],
              let requestedPages = Int(raw), requestedPages > 0,
              claimedActions.insert("grid-scroll").inserted else { return }
        let target = min(requestedPages, 20) * FunctionalQAMetadataProvider.pageSize
        var visited = Set<String>()
        for _ in 0..<80 {
            guard !Task.isCancelled, viewModel.error == nil else { return }
            let items = viewModel.results
            for item in items.enumerated() where item.offset % 4 == 3 || item.offset == items.count - 1 {
                guard !Task.isCancelled else { return }
                if visited.insert(item.element.id).inserted {
                    scrollTo(item.element.id)
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
            if viewModel.results.count >= target || !viewModel.hasMore {
                let uniqueCount = Set(viewModel.results.map(\.id)).count
                Logger(subsystem: "com.tgk30.VPStudio", category: "FunctionalSimulatorQA")
                    .info("grid scroll completed results=\(viewModel.results.count) unique=\(uniqueCount)")
                if measuresSearchScrollRoundTrip {
                    scrollProbeIDs = viewModel.results.map(\.id)
                    if measuresSearchFirstReturnScroll {
                        guard await moveToFirstScrollControlOrigin(scrollTo: scrollTo) else { return }
                        firstScrollControlOffset = scrollOffset
                        guard await measureSearchScroll(viewModel: viewModel, phase: "before", scrollTo: scrollTo),
                              await moveToFirstScrollControlOrigin(scrollTo: scrollTo) else { return }
                        completedBeforeScrollProbe = true
                    } else {
                        completedBeforeScrollProbe = await measureSearchScroll(viewModel: viewModel, phase: "before", scrollTo: scrollTo)
                    }
                }
                if verifiesSearchViewportRoundTrip, viewModel.results.count >= 96 {
                    // Measure a deliberately non-top offset after the lazy grid
                    // reaches an interior page. Never seed the production snapshot.
                    viewportSampleReady = false
                    scrollTo(viewModel.results[viewModel.results.count / 2].id)
                    try? await Task.sleep(for: .seconds(1))
                    viewportSampleReady = !Task.isCancelled && scrollOffset > 200
                }
                return
            }
            try? await Task.sleep(for: .seconds(1))
        }
        Logger(subsystem: "com.tgk30.VPStudio", category: "FunctionalSimulatorQA")
            .error("grid scroll timed out results=\(viewModel.results.count)")
    }

    @MainActor
    private static func exerciseSearchPageRecovery(viewModel: SearchViewModel, scrollTo: (String) -> Void) async {
        let logger = Logger(subsystem: "com.tgk30.VPStudio", category: "FunctionalSimulatorQA")
        let ids = viewModel.results.map(\.id)
        guard ids.count == FunctionalQAMetadataProvider.pageSize,
              let first = ids.first, let tail = ids.last, viewModel.currentPage == 1 else { return }
        let generation = viewModel.searchGeneration
        // Let the viewport's initial restoration finish before driving it.
        // A direct jump from the mount task to an unmaterialized lazy cell
        // can be ignored while the first window layout is still settling.
        try? await Task.sleep(for: .milliseconds(1200))
        guard !Task.isCancelled, viewModel.searchGeneration == generation else { return }
        let initialMountCount = viewportMountCount
        for index in stride(from: 3, to: ids.count, by: 4) {
            guard !Task.isCancelled, viewModel.searchGeneration == generation else { return }
            if viewModel.isLoadingMore { break }
            scrollTo(ids[index])
            try? await Task.sleep(for: .milliseconds(340))
        }
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled, viewModel.isLoadingMore, searchViewportFrame.height > 0, scrollOffset > 100 else {
            logger.error("QA-PAGE no pending request at a non-top viewport offset=\(scrollOffset) height=\(searchViewportFrame.height) pending=\(viewModel.isLoadingMore)")
            return
        }
        let frame = searchViewportFrame
        let offset = scrollOffset
        for _ in 0..<60 where viewModel.isLoadingMore && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled, viewModel.searchGeneration == generation,
              viewModel.paginationError != nil, viewModel.results.map(\.id) == ids, viewModel.currentPage == 1 else {
            logger.error("QA-PAGE retained failure not reached")
            return
        }
        let yDelta = abs(frame.minY - searchViewportFrame.minY)
        let heightDelta = abs(frame.height - searchViewportFrame.height)
        let offsetDelta = abs(offset - scrollOffset)
        logger.info("QA-PAGE failure rows=\(ids.count) page=1 viewportYDelta=\(yDelta) heightDelta=\(heightDelta) offset=\(offset) offsetDelta=\(offsetDelta) mounts=\(viewportMountCount - initialMountCount)")

        // Leave the loaded tail and return to it using the real lazy layout.
        scrollTo(first)
        try? await Task.sleep(for: .milliseconds(700))
        guard !Task.isCancelled else { return }
        scrollTo(tail)
        try? await Task.sleep(for: .milliseconds(700))
        guard !Task.isCancelled, viewModel.searchGeneration == generation,
              viewModel.paginationError != nil, !viewModel.isLoadingMore, viewModel.currentPage == 1 else {
            logger.error("QA-PAGE reappearing cells retried a failed page")
            return
        }
        scrollTo("search-page-footer")
        logger.info("QA-PAGE retry footer ready")
        try? await Task.sleep(for: .seconds(12))
        guard !Task.isCancelled, viewModel.searchGeneration == generation else { return }
        let retryOffset = scrollOffset
        logger.info("QA-PAGE retry start offset=\(retryOffset)")
        viewModel.retry()
        for _ in 0..<40 where viewModel.isLoadingMore && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard !Task.isCancelled, viewModel.searchGeneration == generation else { return }
        let appended = viewModel.results.map(\.id)
        guard viewModel.currentPage == 2, viewModel.error == nil,
              appended.count == ids.count * 2, Set(appended).count == appended.count,
              appended.prefix(ids.count).elementsEqual(ids) else {
            logger.error("QA-PAGE explicit retry did not append the expected page")
            return
        }
        try? await Task.sleep(for: .milliseconds(600))
        guard !Task.isCancelled, viewModel.searchGeneration == generation else { return }
        logger.info("QA-PAGE retry appended rows=\(appended.count) page=2 offset=\(scrollOffset) beforeRetry=\(retryOffset)")
    }

    /// Sample app callbacks without observing or changing any view or requesting a
    /// different refresh rate. Callback gaps are not compositor frame times.
    @MainActor
    private final class SearchDisplayLinkProbe: NSObject {
        private var link: CADisplayLink?
        private var startedAt: CFTimeInterval = 0
        private var firstCallbackAt: CFTimeInterval?
        private var lastCallbackAt: CFTimeInterval?
        private var callbackGaps: [Double] = []
        private var reportedPeriods: [Double] = []
        private var sampleLimitReached = false

        func start() {
            callbackGaps.reserveCapacity(2_400)
            reportedPeriods.reserveCapacity(2_400)
            let link = CADisplayLink(target: self, selector: #selector(record(_:)))
            self.link = link
            startedAt = CACurrentMediaTime()
            link.add(to: .main, forMode: .common)
        }

        @objc private func record(_ link: CADisplayLink) {
            guard callbackGaps.count < 8_192 else {
                sampleLimitReached = true
                stop()
                return
            }
            let now = CACurrentMediaTime()
            guard now.isFinite else { return }
            if let lastCallbackAt {
                guard now > lastCallbackAt else { return }
                callbackGaps.append((now - lastCallbackAt) * 1_000)
            } else {
                firstCallbackAt = now
            }
            lastCallbackAt = now
            let period = link.targetTimestamp - link.timestamp
            if period.isFinite, period > 0 {
                reportedPeriods.append(period * 1_000)
            }
        }

        func stop() {
            link?.invalidate()
            link = nil
        }

        func report(phase: String, logger: Logger) {
            let endedAt = CACurrentMediaTime()
            stop()
            let elapsed = endedAt - startedAt
            let span = (lastCallbackAt ?? startedAt) - (firstCallbackAt ?? startedAt)
            guard elapsed > 0, span / elapsed >= 0.9, callbackGaps.count >= 10,
                  !reportedPeriods.isEmpty, !sampleLimitReached else {
                logger.error("scroll display link insufficient phase=\(phase, privacy: .public) gaps=\(self.callbackGaps.count) spanSeconds=\(span) elapsedSeconds=\(elapsed)")
                return
            }
            let gaps = callbackGaps.sorted()
            let periods = reportedPeriods.sorted()
            func percentile(_ fraction: Double) -> Double {
                gaps[Int(Double(gaps.count - 1) * fraction)]
            }
            let over33ms = gaps.count - (gaps.firstIndex { $0 > 33.5 } ?? gaps.count)
            let over50ms = gaps.count - (gaps.firstIndex { $0 > 50.0 } ?? gaps.count)
            let over100ms = gaps.count - (gaps.firstIndex { $0 > 100.0 } ?? gaps.count)
            if measuresSearchFirstReturnScroll, let firstCallbackAt, let lastCallbackAt {
                let firstDelay = (firstCallbackAt - startedAt) * 1_000
                let tail = (endedAt - lastCallbackAt) * 1_000
                logger.info("first scroll callback edges phase=\(phase, privacy: .public) startMs=\(firstDelay) tailMs=\(tail)")
            }
            logger.info("scroll display link phase=\(phase, privacy: .public) gaps=\(gaps.count) spanSeconds=\(span) elapsedSeconds=\(elapsed) periodMinMs=\(periods.first ?? 0) periodP50ms=\(periods[periods.count / 2]) periodMaxMs=\(periods.last ?? 0) gapP50ms=\(percentile(0.50)) gapP95ms=\(percentile(0.95)) gapP99ms=\(percentile(0.99)) gapMaxMs=\(gaps.last ?? 0) over33_5ms=\(over33ms) over50ms=\(over50ms) over100ms=\(over100ms)")
        }
    }

    /// Use the same interior row in all three windows. Only the immediate
    /// return window is allowed to start without a positioning preflight.
    @MainActor
    private static func moveToFirstScrollControlOrigin(scrollTo: (String) -> Void) async -> Bool {
        let middle = scrollProbeIDs.count / 2
        guard !Task.isCancelled, middle + 96 < scrollProbeIDs.count else { return false }
        // Finish the previous 200 ms animated command before setting up a
        // control. An immediate jump out of that command was ignored.
        do {
            try await Task.sleep(for: .milliseconds(300))
            for _ in 0..<3 {
                scrollTo(scrollProbeIDs[middle])
                try await Task.sleep(for: .milliseconds(850))
                let origin = scrollOffset
                try await Task.sleep(for: .milliseconds(100))
                if origin > 200, abs(scrollOffset - origin) <= 2,
                   firstScrollControlOffset.map({ abs(origin - $0) <= 4 }) ?? true { return true }
            }
        } catch { return false }
        Logger(subsystem: "com.tgk30.VPStudio", category: "FunctionalSimulatorQA")
            .error("first scroll control origin mismatched offset=\(scrollOffset) expected=\(firstScrollControlOffset ?? -1)")
        return false
    }

    /// Matched grid workload. Sleep lateness measures main-actor scheduling,
    /// not display FPS, compositor hitches, or the latency of a gaze/pinch gesture.
    @MainActor @discardableResult
    private static func measureSearchScroll(
        viewModel: SearchViewModel, phase: String, scrollTo: (String) -> Void
    ) async -> Bool {
        let logger = Logger(subsystem: "com.tgk30.VPStudio", category: "FunctionalSimulatorQA")
        guard !scrollProbeIDs.isEmpty, viewModel.results.map(\.id) == scrollProbeIDs else {
            logger.error("scroll probe rejected phase=\(phase): unmatched results")
            return false
        }
        let path: [String]
        if measuresSearchFirstReturnScroll {
            let middle = scrollProbeIDs.count / 2
            guard middle + 96 < scrollProbeIDs.count else { return false }
            path = stride(from: middle + 8, through: middle + 96, by: 8).map { scrollProbeIDs[$0] }
        } else {
            let forward = stride(from: 0, to: scrollProbeIDs.count, by: 8).map { scrollProbeIDs[$0] }
            path = forward + forward.reversed()
        }
        let initialOffset = scrollOffset
        let controlOffsetDelta = initialOffset - (firstScrollControlOffset ?? initialOffset)
        var firstCommandAfterReturnMilliseconds: Double = -1
        var delays: [Double] = []
        let clock = ContinuousClock()
        scrollMinimum = scrollOffset
        scrollMaximum = scrollOffset
        scrollGeometryChanges = 0
        measuringScroll = true
        let displayLink = measuresSearchDisplayLink ? SearchDisplayLinkProbe() : nil
        defer {
            displayLink?.stop()
            measuringScroll = false
        }
        logger.info("scroll probe began phase=\(phase) count=\(scrollProbeIDs.count) actions=\(path.count)")
        displayLink?.start()
        for id in path {
            guard !Task.isCancelled, viewModel.error == nil else {
                logger.error("scroll probe interrupted phase=\(phase) actions=\(delays.count)")
                return false
            }
            let start = clock.now
            if delays.isEmpty, phase == "after", let readyAt = searchReadyAfterCloseAt {
                firstCommandAfterReturnMilliseconds = (CACurrentMediaTime() - readyAt) * 1_000
            }
            scrollTo(id)
            do { try await Task.sleep(for: .milliseconds(150)) }
            catch { logger.error("scroll probe cancelled phase=\(phase)"); return false }
            let duration = start.duration(to: clock.now).components
            let elapsed = Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15
            delays.append(max(0, elapsed - 150))
        }
        let sorted = delays.sorted()
        guard scrollGeometryChanges > 1, scrollMaximum - scrollMinimum > 100 else {
            logger.error("scroll probe rejected phase=\(phase): no measured scroll movement")
            return false
        }
        displayLink?.report(phase: phase, logger: logger)
        if measuresSearchFirstReturnScroll {
            logger.info("first scroll origin phase=\(phase, privacy: .public) offset=\(initialOffset) controlDelta=\(controlOffsetDelta) returnToCommandMs=\(firstCommandAfterReturnMilliseconds)")
        }
        logger.info("scroll probe completed phase=\(phase) count=\(scrollProbeIDs.count) actions=\(delays.count) geometryChanges=\(scrollGeometryChanges) offsetMin=\(Double(scrollMinimum)) offsetMax=\(Double(scrollMaximum)) schedulingP50ms=\(sorted[sorted.count / 2]) schedulingP95ms=\(sorted[min(sorted.count - 1, sorted.count * 95 / 100)]) schedulingMaxms=\(sorted.last ?? 0)")
        return true
    }

    static func seed(database: DatabaseManager, settings: SettingsManager) async throws {
        guard isEnabled,
              try await !settings.getBool(key: "qa_functional_seed_v1") else { return }
        try await settings.setString(key: SettingsKeys.omdbApiKey, value: "simulator-fixture-only")
        try await settings.setString(key: SettingsKeys.omdbProviderPlan, value: "paid")
        for item in LibraryPreviewSeed.mediaItems.values {
            try await database.saveMediaItem(item)
        }
        for entry in LibraryPreviewSeed.entries {
            try await database.addToLibrary(entry)
        }
        for (index, entry) in (DiscoverPreviewSeed.movies.prefix(1) + DiscoverPreviewSeed.shows.prefix(2)).enumerated() {
            let preview = DiscoverPreviewSeed.preview(entry)
            let item = try await FunctionalQAMetadataProvider().getDetail(id: preview.id, type: preview.type)
            try await database.saveMediaItem(item)
            try await database.saveWatchHistory(WatchHistory(
                id: "functional-resume-\(index)", mediaId: item.id,
                title: item.title, progress: Double(index + 1) * 900, duration: 5400,
                watchedAt: Date(), isCompleted: false
            ))
        }
        try await settings.setBool(key: "qa_functional_seed_v1", value: true)
    }
}

struct FunctionalQAMetadataProvider: MetadataProvider, DetailMetadataProviding {
    let supportsAdvancedDiscoveryFilters = true
    var supportsTitlePeople: Bool {
        FunctionalSimulatorQA.verifiesCastPlaybackReturn || FunctionalSimulatorQA.showsFixtureCast
    }

    func getTitleCast(tmdbId: Int, type: MediaType) async throws -> [TitleCastMember] {
        guard supportsTitlePeople, tmdbId == 90101, type == .movie else { return [] }
        if FunctionalSimulatorQA.showsFixtureCast {
            return (0..<12).map {
                TitleCastMember(id: 90200 + $0, name: "Fixture Actor \($0 + 1)", character: "Role \($0 + 1)", profilePath: nil)
            }
        }
        return [TitleCastMember(id: 90102, name: "Morgan Keene", character: "Pilot", profilePath: nil)]
    }

    func getPersonFilmography(tmdbId: Int) async throws -> [MediaPreview] {
        if FunctionalSimulatorQA.showsFixtureCast { return Array(Self.catalog.filter { $0.type == .movie }.prefix(24)) }
        guard supportsTitlePeople, tmdbId == 90102 else { return [] }
        let credits = Self.catalog.filter { $0.id == FunctionalSimulatorQA.castPlaybackTitleID }
        guard FunctionalSimulatorQA.verifiesFilmographyRefinement else { return credits }
        return [
            MediaPreview(id: "qa-film-credit-older", type: .movie, title: "Oppenheimer: Early Years", year: 1975),
            MediaPreview(id: "qa-film-credit-series", type: .series, title: "Oppenheimer Archive", year: 2023),
            MediaPreview(id: "qa-film-credit-unknown", type: .movie, title: "A Night at the Library")
        ] + credits
    }

    private static let failures = FunctionalCollectionQAFailureGate()
    var supportsReleaseCalendar: Bool {
        ProcessInfo.processInfo.environment["VPSTUDIO_QA_CALENDAR_SCENARIO"] != "unsupported"
    }

    func getCalendarMovieReleases(source: CalendarMovieRelease.Source) async throws -> [CalendarMovieRelease] {
        let scenario = ProcessInfo.processInfo.environment["VPSTUDIO_QA_CALENDAR_SCENARIO"]
        if scenario == "error" || (scenario == "partial" && source == .upcoming) { throw URLError(.cannotConnectToHost) }
        if scenario == "empty" { return [] }
        let today = ReleaseCalendarDay.today()
        return Array(Self.catalog.filter { $0.type == .movie }.prefix(6)).enumerated().map { index, media in
            CalendarMovieRelease(media: media, date: today.adding(days: [-3, 0, 1, 4, 10, 32][index])!, source: source)
        }
    }

    static let pageSize = 24
    private static let logger = Logger(subsystem: "com.tgk30.VPStudio", category: "FunctionalSimulatorQA")

    var capabilities: MetadataProviderCapabilities {
        MetadataProviderCapabilities(
            suppliesIMDbRatings: true, supportsYearFiltering: true,
            supportsGenreFiltering: true, supportsReleaseDateRangeFiltering: true,
            supportsOriginalLanguageFiltering: true, acceptsLegacyNumericIdentifiers: false,
            supportsPersonCreditSearch: false,
            discoverySemantics: Self.scenario == "unavailable" ? .unavailable : Self.scenario.hasPrefix("live") ? .live : .curatedSnapshot,
            artworkCoverage: .posterAndBackdrop
        )
    }

    static let catalog: [MediaPreview] = {
        let originals = DiscoverPreviewSeed.movies + DiscoverPreviewSeed.shows
        return (0..<480).map { index in
            let source = originals[index % originals.count]
            var item: MediaPreview
            if index < originals.count {
                item = DiscoverPreviewSeed.preview(source)
            } else {
                item = MediaPreview(
                    id: IMDbIdentifierPolicy.canonicalMediaID(imdbID: "tt\(90_000_000 + index)", type: source.type)!,
                    type: source.type, title: "Cinema \(String(format: "%03d", index)) — \(source.title)",
                    year: 2000 + index % 25,
                    posterPath: index.isMultiple(of: 13) ? nil : source.poster,
                    backdropPath: index.isMultiple(of: 13) ? nil : source.backdrop,
                    imdbRating: Double(50 + index % 45) / 10, tmdbId: nil
                )
            }
            if FunctionalSimulatorQA.usesDistinctSearchArtwork {
                item.posterPath = "/vpstudio-qa-artwork-search-\(String(format: "%03d", index)).jpg"
                item.backdropPath = nil
            }
            return item
        }
    }()

    private static var scenario: String { ProcessInfo.processInfo.environment["VPSTUDIO_QA_CATALOG_SCENARIO"] ?? "" }
    private static let exactSearchFixture = MediaItem(
        id: "series-omdb-tt14986406", type: .series, title: "Bleach: Thousand-Year Blood War",
        year: 2022, overview: "Simulator catalog fixture for exact title and episode recovery.",
        genres: ["Animation"]
    )
    static let upcomingCatalog: [MediaPreview] = Array(catalog.filter { $0.type == .movie }.prefix(8)).enumerated().map { index, source in
        MediaPreview(id: IMDbIdentifierPolicy.canonicalMediaID(imdbID: "tt\(98_000_000 + index)", type: .movie)!,
                     type: .movie, title: "Upcoming \(index + 1): \(source.title)",
                     year: Calendar(identifier: .gregorian).component(.year, from: Date()) + 1,
                     posterPath: source.posterPath, backdropPath: source.backdropPath, imdbRating: nil, tmdbId: nil)
    }

    private static func index(for id: String) -> Int {
        catalog.firstIndex(where: { $0.id == id }) ?? (catalog.count + (upcomingCatalog.firstIndex(where: { $0.id == id }) ?? 0))
    }
    private static func genres(at index: Int) -> Set<Int> { [[18], [12], [18, 12], [35]][index % 4] }
    private static func runtime(at index: Int) -> Int { 60 + (index % 6) * 30 }
    private static func checkCollectionFailure(page: Int) async throws {
        if scenario == "live-page-error-once", page == 2, await failures.claim("page-two") { throw URLError(.notConnectedToInternet) }
    }

    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        try await search(query: query, type: type, page: page, year: nil, language: nil)
    }

    func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws -> MetadataSearchResult {
        try await Task.sleep(for: .milliseconds(150))
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if query == "error" { throw URLError(.notConnectedToInternet) }
        if FunctionalSimulatorQA.verifiesSpellingSuggestion, query == "oppenh" {
            Self.logger.info("spelling fixture probe began")
            try await Task.sleep(for: .seconds(5))
        }
        if FunctionalSimulatorQA.verifiesSearchPageRecovery, query == "all", page == 2,
           await Self.failures.claim("search-page-two") {
            // Hold the in-flight footer long enough for an independent layout sample.
            Self.logger.info("QA-PAGE fixture first page-two request")
            try await Task.sleep(for: .seconds(3))
            throw URLError(.notConnectedToInternet)
        }
        if page == 1, query == "bleach thousand year blood wars",
           type == nil || type == .series, year == nil || year == 2022,
           Self.scenario == "first-title-outage" || Self.scenario == "first-title-outage-unresolved" {
            Self.logger.info("fixture first exact-title text request returned 503")
            throw TMDBError.httpError(503, "Simulator catalog outage")
        }
        if Self.scenario == "exact-title-recovery", query.contains("bleach"),
           type == nil || type == .series, year == nil || year == 2004 {
            Self.logger.info("fixture search returned the 2004 series, not the queried sequel")
            return paged([MediaPreview(id: "series-omdb-tt0434665", type: .series, title: "Bleach",
                                       year: 2004, imdbRating: nil, tmdbId: nil)], page: page)
        }
        let searchCatalog = FunctionalSimulatorQA.capturesUnmovedSearchReturn
            ? Self.catalog.prefix(216) : Self.catalog[...]
        let items = searchCatalog.filter {
            (type == nil || $0.type == type) && (year == nil || $0.year == year)
                && (query == "all" || $0.title.lowercased().contains(query))
        }
        Self.logger.info("fixture search page=\(page) matches=\(items.count)")
        return paged(items, page: page)
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        if Self.scenario == "exact-title-recovery" || Self.scenario == "first-title-outage",
           type == Self.exactSearchFixture.type,
           IMDbIdentifierPolicy.appScopedID(in: id) == "tt14986406" {
            Self.logger.info("fixture detail resolved exact series tt14986406")
            return Self.exactSearchFixture
        }
        guard let preview = (Self.catalog + Self.upcomingCatalog).first(where: {
            $0.type == type && ($0.id == id || IMDbIdentifierPolicy.appScopedID(in: $0.id) == id)
        }) else { throw MetadataProviderError.unsupportedIdentifier(id) }
        return MediaItem(
            id: preview.id, type: preview.type, title: preview.title, year: preview.year,
            posterPath: preview.posterPath, backdropPath: preview.backdropPath,
            overview: "Deterministic simulator fixture. Metadata, library changes, and season selection use the production screens and database.",
            genres: Self.genres(at: Self.index(for: preview.id)).sorted().map { $0 == 18 ? "Drama" : $0 == 12 ? "Adventure" : "Comedy" }, imdbRating: preview.imdbRating,
            runtime: type == .series ? 45 : Self.runtime(at: Self.index(for: preview.id)),
            tmdbId: supportsTitlePeople && (preview.id == "movie-omdb-tt15239678"
                || FunctionalSimulatorQA.showsFixtureCast && type == .movie) ? 90101 : nil
        )
    }

    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
        if Self.scenario == "error" || Self.scenario == "live-error" { throw URLError(.notConnectedToInternet) }
        if Self.scenario == "empty" || Self.scenario == "live-empty" { return paged([], page: page) }
        try await Self.checkCollectionFailure(page: page)
        Self.logger.info("fixture collection trending type=\(type.rawValue) page=\(page)")
        return paged(Self.catalog.filter { $0.type == type }, page: page)
    }

    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        if category == .upcoming { return paged(Self.upcomingCatalog, page: page) }
        return try await discover(type: type, filters: DiscoverFilters(sortBy: category == .topRated ? .ratingDesc : .popularityDesc, page: page))
    }

    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
        try await Task.sleep(for: .milliseconds(150))
        try await Self.checkCollectionFailure(page: filters.page)
        let items = Self.catalog.filter { item in
            let date = "\(item.year ?? 0)-01-01"
            let index = Self.index(for: item.id)
            let requestedGenres = Set(filters.genreIds + (filters.genreId.map { [$0] } ?? []))
            return item.type == type
                && (filters.year == nil || item.year == filters.year)
                && (filters.minRating == nil || (item.imdbRating ?? 0) >= filters.minRating!)
                && requestedGenres.isSubset(of: Self.genres(at: index))
                && (filters.releaseDateGte == nil || date >= filters.releaseDateGte!)
                && (filters.releaseDateLte == nil || date <= filters.releaseDateLte!)
                && (filters.minVotes == nil || 50 + (index % 20) * 100 >= filters.minVotes!)
                && (type == .series || filters.maxRuntimeMinutes == nil || Self.runtime(at: index) <= filters.maxRuntimeMinutes!)
                && (filters.originalLanguage == nil || DiscoverCollectionFilterDraft.languages[index % DiscoverCollectionFilterDraft.languages.count].code == filters.originalLanguage)
        }
        // Popularity is a stable fixture order; the client owns ascending-page accumulation.
        let ordered = filters.sortBy == .popularityAsc
            ? (filters.usesCatalogSemantics ? Array(items.reversed()) : items)
            : MetadataSearchResultSortPolicy.sort(items, by: filters.sortBy)
        let genres = filters.genreIds.map(String.init).joined(separator: ",")
        Self.logger.info("fixture discover page=\(filters.page) matches=\(items.count) type=\(type.rawValue, privacy: .public) genres=\(genres, privacy: .public) from=\(filters.releaseDateGte ?? "any", privacy: .public) to=\(filters.releaseDateLte ?? "any", privacy: .public) rating=\(filters.minRating?.description ?? "any", privacy: .public) votes=\(filters.minVotes?.description ?? "any", privacy: .public) runtime=\(filters.maxRuntimeMinutes?.description ?? "any", privacy: .public) language=\(filters.originalLanguage ?? "any", privacy: .public) sort=\(filters.sortBy.rawValue, privacy: .public)")
        return paged(ordered, page: filters.page)
    }

    func getGenres(type: MediaType) async throws -> [Genre] {
        if Self.scenario == "live-genres-error-once", await Self.failures.claim("genres-\(type.rawValue)") { throw URLError(.notConnectedToInternet) }
        return [Genre(id: 18, name: "Drama"), Genre(id: 12, name: "Adventure"), Genre(id: 35, name: "Comedy")]
    }

    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        paged([], page: page)
    }

    func getSeasons(id: String, type: MediaType) async throws -> [Season] {
        _ = try await getDetail(id: id, type: type)
        let seasons = DetailPreviewSeed.seasons(for: type)
        guard Self.scenario == "long-episode-browser" else { return seasons }
        return seasons.map { season in
            var result = season
            result.episodeCount = 24
            return result
        }
    }

    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
        let item = try await getDetail(id: id, type: type)
        guard type == .series, (1...3).contains(season) else { return [] }
        let scenario = ProcessInfo.processInfo.environment["VPSTUDIO_QA_CALENDAR_SCENARIO"]
        if scenario == "error" { throw URLError(.cannotConnectToHost) }
        if scenario == "empty" { return [] }
        return (1...(Self.scenario == "long-episode-browser" ? 24 : 8)).map { number in
            Episode(id: "\(item.id)-s\(season)e\(number)", mediaId: item.id,
                    seasonNumber: season, episodeNumber: number, title: "Episode \(number)",
                    overview: "Simulator episode fixture: season \(season), episode \(number).", airDate: scenario == nil ? nil : ReleaseCalendarDay.today().adding(days: (number - 1) * 3)?.rawValue,
                    stillPath: item.backdropPath, runtime: 45)
        }
    }

    private func paged(_ items: [MediaPreview], page: Int) -> MetadataSearchResult {
        let page = max(1, page)
        let start = min(items.count, (page - 1) * Self.pageSize)
        let end = min(items.count, start + Self.pageSize)
        return MetadataSearchResult(items: Array(items[start..<end]), page: page,
                                    totalPages: max(1, (items.count + Self.pageSize - 1) / Self.pageSize),
                                    totalResults: items.count)
    }
}

private actor FunctionalCollectionQAFailureGate {
    private var claimed: Set<String> = []
    func claim(_ id: String) -> Bool { claimed.insert(id).inserted }
}
#endif
