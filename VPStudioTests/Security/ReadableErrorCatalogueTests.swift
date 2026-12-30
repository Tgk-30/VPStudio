import Foundation
import Testing
@testable import VPStudio

/// Batch 53 (Turn AB): "Invalid torrent hash: REDACTED". Every error a person
/// can be shown goes through the display sanitiser here with realistic
/// values (hashes, signed links, magnets, tokens, IDs). None may read
/// "REDACTED" or carry the value; the log keeps the redacted form.
@Suite("Readable error catalogue")
struct ReadableErrorCatalogueTests {
    private static let hash = "0123456789abcdef0123456789abcdef01234567"
    private static let signed = "https://cdn.example.com/movie.mkv?token=tok-0987654321&sig=abcdef0123456789"
    private static let magnet = "magnet:?xt=urn:btih:\(hash)&dn=Movie&tr=udp://tracker.example:80"
    private static let token = "sk-live-1234567890abcdef"

    private static let catalogue: [AppError] = [
        .network(.invalidURL(signed)), .network(.unauthorized), .network(.notFound("tt1234567")),
        .network(.notFound("title details")), .network(.rateLimited), .network(.timeout), .network(.offline),
        .network(.invalidResponse), .network(.server(statusCode: 503, message: "Gateway failed for \(signed)")),
        .network(.transport("Connection to \(signed) was reset")),
        .debrid(.unauthorized), .debrid(.notPremium), .debrid(.invalidHash(hash)), .debrid(.torrentNotFound("TBX\(hash)")),
        .debrid(.fileUnmatched), .debrid(.fileNotReady("Still adding \(hash)")), .debrid(.rateLimited),
        .debrid(.unavailableForLegalReasons(signed)), .debrid(.httpError(500, signed)),
        .debrid(.networkError("Bearer \(token) refused")), .debrid(.timeout), .debrid(.noEpisodeFile(service: "Real-Debrid")),
        .indexer(.allIndexersFailed("QA Loopback: request to \(signed) failed")), .indexer(.incompleteSearch("apikey=\(token)")),
        .indexer(.queryFailed(magnet)), .indexer(.notConfigured),
        .player(.invalidStreamURL(signed)), .player(.startupTimeout(.avPlayer)),
        .player(.initializationFailed(.ksPlayer, "Could not open \(signed)")), .player(.unsupportedFormat("XviD")),
        .player(.playbackFailed("Lost \(magnet)")),
        .unknown("Couldn’t read \(signed)"), .unknown(AppError.versionNotReadyForDownloadMessage),
    ]

    @Test func noShownErrorReadsRedactedOrCarriesTheValue() {
        for error in Self.catalogue {
            for text in [error.errorDescription, error.recoverySuggestion].compactMap({ $0 }) {
                #expect(!text.contains("REDACTED"), "\(error): \(text)")
                for value in [Self.hash, Self.token, "tok-0987654321", "abcdef0123456789", "cdn.example.com"] {
                    #expect(!text.contains(value), "\(error): \(text)")
                }
                #expect(!text.trimmingCharacters(in: .whitespaces).isEmpty, "\(error)")
            }
        }
    }

    /// Batch 53c: every path that shows an error's text on screen. One leaky
    /// error goes through each; none may show "REDACTED" or a hidden value.
    @Test func everyScreenPathLeavesHiddenValuesOut() {
        struct Leaky: LocalizedError {
            static let text = "Failed https://api.example.com/x?apikey=sk-live-1234567890abcdef token tok0987654321abcdef "
                + "Authorization: Bearer bearerSecret1234567890 hash \(ReadableErrorCatalogueTests.hash)"
            var errorDescription: String? { Self.text }
        }
        let leaky = Leaky()
        let config = IndexerConfig(id: "qa", name: "QA", indexerType: .torznab, baseURL: "https://indexer.example",
                                   apiKey: "k", isActive: true, priority: 0)
        let shown: [(String, String?)] = [
            ("detail", DetailErrorPresentationPolicy.displayMessage(for: leaky)),
            ("app state", AppStateErrorPresentationPolicy.displayMessage(for: leaky)),
            ("search", SearchErrorPresentationPolicy.displayMessage(for: leaky)),
            ("environments", EnvironmentErrorPresentationPolicy.displayMessage(for: leaky)),
            ("environment settings", EnvironmentSettingsErrorPresentationPolicy.displayMessage(for: leaky)),
            ("metadata settings", MetadataSettingsPolicy.validationFailureDescription(for: leaky)),
            ("setup wizard", SetupWizardErrorPresentationPolicy.displayMessage(for: leaky)),
            ("sync settings", SyncSettingsErrorPresentationPolicy.displayMessage(for: leaky)),
            ("discover collection", DiscoverCollectionErrorPolicy.message(for: leaky)),
            ("player", PlayerViewErrorPresentationPolicy.displayMessage(for: leaky)),
            ("scrobble", ScrobbleCoordinator.sanitizedErrorMessage(operation: "Trakt start scrobble failed", error: leaky)),
            ("trakt sync", TraktSyncOrchestrator.sanitizedSyncError(prefix: "Push watchlist", error: leaky)),
            ("trakt identifier", TraktError.invalidIdentifier(Leaky.text).errorDescription),
            ("AI provider body", AIHTTPTransport.sanitizedHTTPErrorMessage(from: Data(Leaky.text.utf8))),
            ("indexer test", IndexerSettingsView.connectionFailureNotice(
                for: URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: Leaky.text]), config: config).message),
            ("torznab reply", TorznabErrorReply(code: 900, reason: Leaky.text).errorDescription),
            ("app error", AppError(leaky).errorDescription),
            ("display text", IndexerLogSanitizer.displayText(Leaky.text)),
        ]
        for (path, text) in shown {
            guard let text else { continue }
            #expect(!text.contains("REDACTED"), "\(path): \(text)")
            for value in ["sk-live-1234567890abcdef", "tok0987654321abcdef", "bearerSecret1234567890", Self.hash, "api.example.com"] {
                #expect(!text.contains(value), "\(path): \(text)")
            }
        }
    }

    @Test func theDetailPresentationLeavesHiddenValuesOut() {
        struct Leaky: LocalizedError { var errorDescription: String? { "Invalid torrent hash: \(ReadableErrorCatalogueTests.hash)" } }
        let shown = DetailErrorPresentationPolicy.displayMessage(for: Leaky())
        #expect(!shown.contains("REDACTED") && !shown.contains(Self.hash), "\(shown)")
        #expect(shown == "Invalid torrent hash", "\(shown)")
    }

    @Test func anUncachedReleasesDownloadSaysItIsNotReadyYetWithoutRetry() throws {
        var torrent = TorrentResult.fromSearch(infoHash: Self.hash, title: "Harbor.2009.1080p.BluRay.x264", sizeBytes: 1,
                                               seeders: 1, leechers: 0, indexerName: "QA")
        torrent.isCached = false
        let shown = AppError(DetailViewModel.downloadFailure(DebridError.fileNotReady("not ready"), torrent: torrent))
        #expect(shown.errorDescription == "This version isn’t ready on your debrid service yet. Choose a version marked Ready, or use Wait & Play to add it first.")
        #expect(shown.recoverySuggestion == nil, "no Retry for a version that isn't ready")
        torrent.isCached = true
        let cached = AppError(DetailViewModel.downloadFailure(DebridError.fileNotReady("not ready"), torrent: torrent))
        #expect(cached.errorDescription == "File not ready: not ready", "a ready version keeps its own reason")
        #expect(LoadingPhase.downloadQueue.failureTitle == "Couldn’t Download This Version")
        #expect(LoadingPhase.streamResolution.failureTitle == "Couldn’t Open This Version")
    }

    @Test func theFixtureReportsAnUnlistedVersionAsNotReadyNotAsAnInvalidHash() async throws {
        let fixture = QADebridFixture(hash: String(repeating: "3d", count: 20), serviceType: .realDebrid,
            streamURLs: [try #require(URL(string: "https://fixtures.example/stream.mkv"))], fileName: "Fixture.mkv")
        let service = QADebridService(fixture: fixture)
        await #expect(throws: DebridError.fileNotReady("This version isn’t on the debrid service yet.")) {
            _ = try await service.addMagnet(hash: Self.hash)
        }
        await #expect(throws: DebridError.invalidHash("not-a-hash")) {
            _ = try await service.addMagnet(hash: "not-a-hash")
        }
    }
}
