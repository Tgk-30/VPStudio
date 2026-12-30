import Foundation
import Testing
@testable import VPStudio

@Suite("QA Runtime Options")
struct QARuntimeOptionsTests {
    @Test
    func sleepNanosecondsClampsNegativeSecondsToZero() {
        #expect(QARuntimeOptions.sleepNanoseconds(for: -5) == 0)
        #expect(QARuntimeOptions.sleepNanoseconds(for: 0) == 0)
    }

    @Test
    func sleepNanosecondsConvertsSecondsToNanoseconds() {
        #expect(QARuntimeOptions.sleepNanoseconds(for: 1.25) == 1_250_000_000)
        #expect(QARuntimeOptions.sleepNanoseconds(for: 0.001) == 1_000_000)
    }

    @Test
    func downloadActionRawValuesMatchSimulatorInputs() {
        #expect(QARuntimeOptions.DownloadAction(rawValue: "cancelFirstActive") == .cancelFirstActive)
        #expect(QARuntimeOptions.DownloadAction(rawValue: "retryFirstFailed") == .retryFirstFailed)
        #expect(QARuntimeOptions.DownloadAction(rawValue: "removeFirst") == .removeFirst)
        #expect(QARuntimeOptions.DownloadAction(rawValue: "removeFirstGroup") == .removeFirstGroup)
        #expect(QARuntimeOptions.DownloadAction(rawValue: "playFirstCompleted") == .playFirstCompleted)
        #expect(QARuntimeOptions.DownloadAction(rawValue: "unknown") == nil)
    }

    @Test
    func environmentSnapshotReadsDirectAndSimctlChildValues() {
        let snapshot = QARuntimeOptions.EnvironmentSnapshot([
            "VPSTUDIO_QA_DIRECT": "direct",
            "SIMCTL_CHILD_VPSTUDIO_QA_CHILD": "child"
        ])

        #expect(snapshot.value("VPSTUDIO_QA_DIRECT") == "direct")
        #expect(snapshot.value("VPSTUDIO_QA_CHILD") == "child")
        #expect(snapshot.value("VPSTUDIO_QA_MISSING") == nil)
        #expect(snapshot.isQAEnabled)
    }

    @Test
    func environmentSnapshotPrefersDirectValueOverSimctlChildValue() {
        let snapshot = QARuntimeOptions.EnvironmentSnapshot([
            "VPSTUDIO_QA_VALUE": "direct",
            "SIMCTL_CHILD_VPSTUDIO_QA_VALUE": "simctl"
        ])

        #expect(snapshot.value("VPSTUDIO_QA_VALUE") == "direct")
    }

    @Test
    func environmentSnapshotDetectsOnlyQAPrefixedKeys() {
        #expect(!QARuntimeOptions.EnvironmentSnapshot([:]).isQAEnabled)
        #expect(!QARuntimeOptions.EnvironmentSnapshot(["UNRELATED": "1"]).isQAEnabled)
        #expect(QARuntimeOptions.EnvironmentSnapshot(["SIMCTL_CHILD_VPSTUDIO_QA_FLAG": "1"]).isQAEnabled)
    }

    @Test
    func everyHoverEffectStaysUnlessAMeasurementAsksForOne() {
        func single(_ values: [String: String]) -> Bool {
            QARuntimeOptions.usesSingleHover(from: QARuntimeOptions.EnvironmentSnapshot(values))
        }
        #expect(!single([:]))
        for other in ["0", "", "yes", "2"] { #expect(!single(["VPSTUDIO_QA_SINGLE_HOVER": other]), "\(other)") }
        #expect(single(["VPSTUDIO_QA_SINGLE_HOVER": "1"]))
        #expect(single(["SIMCTL_CHILD_VPSTUDIO_QA_SINGLE_HOVER": " 1\n"]))
    }

    @Test
    func anAV1SwitchWithAnUnknownValueLeavesTheChoiceToTheApp() {
        func decoder(_ value: String) -> String? { QARuntimeOptions.av1Decoder(from: .init(["VPSTUDIO_QA_AV1_DECODER": value])) }
        func count(_ value: String) -> Int? { QARuntimeOptions.av1FailAfterPictures(from: .init(["VPSTUDIO_QA_AV1_FAIL_AFTER": value])) }
        #expect(decoder("software") == "software" && decoder(" hardware\n") == "hardware")
        for value in ["1", "", "auto", "Software!", "0"] { #expect(decoder(value) == nil, "\(value)") }
        #expect(count("70") == 70 && count("0") == 0 && count("1") == 1)
        for value in ["inf", "nan", "-1", "2.5", "1e400", "", "many", "99999999999999999999"] { #expect(count(value) == nil, "\(value)") }
        #expect(QARuntimeOptions.av1Decoder(from: .init([:])) == nil && QARuntimeOptions.av1FailAfterPictures(from: .init([:])) == nil)
    }

    /// A trace only writes lines. Carrying one must not turn an ordinary
    /// launch (the owner's headset run) into a QA launch.
    @Test
    func aTraceVariableAloneIsNotAQALaunch() {
        typealias Snapshot = QARuntimeOptions.EnvironmentSnapshot
        let traces = [QAResponsivenessTrace.hangVariable, QAResponsivenessTrace.frameVariable, QAResponsivenessTrace.launchVariable,
                      QAResponsivenessTrace.hangAbortVariable, Snapshot.av1DecoderVariable, Snapshot.av1FailAfterVariable,
                      Snapshot.redrawCausesVariable, Snapshot.playerPushRenewedVariable]
        #expect(traces == ["VPSTUDIO_QA_HANG_TRACE", "VPSTUDIO_QA_FRAME_TRACE", "VPSTUDIO_QA_LAUNCH_TRACE",
                           "VPSTUDIO_QA_HANG_ABORT_SECONDS", "VPSTUDIO_QA_AV1_DECODER", "VPSTUDIO_QA_AV1_FAIL_AFTER",
                           "VPSTUDIO_QA_REDRAW_CAUSES", "VPSTUDIO_QA_PLAYER_PUSH_RENEWED"])
        for name in traces {
            let direct = Snapshot([name: "1"])
            let throughSimctl = Snapshot(["SIMCTL_CHILD_" + name: "1"])
            #expect(!direct.isQAEnabled, "\(name)")
            #expect(!throughSimctl.isQAEnabled, "\(name)")
            // The title page searches for sources and runs its opening action as usual.
            #expect(!QARuntimeOptions.holdsTitlePageActions(in: direct), "\(name)")
            #expect(!QARuntimeOptions.holdsTitlePageActions(in: throughSimctl), "\(name)")
            // The value itself is still there for the trace to read.
            #expect(direct.value(name) == "1")
        }
        // All three together, as a headset sitting carries them.
        let sitting = Snapshot(Dictionary(uniqueKeysWithValues: traces.map { ($0, "1") }))
        #expect(!sitting.isQAEnabled)
        #expect(!QARuntimeOptions.holdsTitlePageActions(in: sitting))
        // Beside a real QA switch the launch is a QA launch as before.
        let qa = Snapshot([QAResponsivenessTrace.hangVariable: "1", "VPSTUDIO_QA_LOOPBACK_ONLY": "1"])
        #expect(qa.isQAEnabled)
        #expect(QARuntimeOptions.holdsTitlePageActions(in: qa))
        // Only the exact names are excused.
        #expect(Snapshot(["VPSTUDIO_QA_HANG_TRACE_EXTRA": "1"]).isQAEnabled)
        #expect(Snapshot(["SIMCTL_CHILD_VPSTUDIO_QA_FRAME_TRACE_2": "1"]).isQAEnabled)
    }

    @Test
    func environmentSnapshotParsesStrictBooleanInputs() {
        let snapshot = QARuntimeOptions.EnvironmentSnapshot([
            "VPSTUDIO_QA_ONE": "1",
            "VPSTUDIO_QA_TRUE": "TRUE",
            "VPSTUDIO_QA_YES": "yes",
            "VPSTUDIO_QA_ON": "on",
            "VPSTUDIO_QA_ZERO": "0",
            "VPSTUDIO_QA_FALSE": "false",
            "VPSTUDIO_QA_SPACED": " true "
        ])

        #expect(snapshot.bool("VPSTUDIO_QA_ONE"))
        #expect(snapshot.bool("VPSTUDIO_QA_TRUE"))
        #expect(snapshot.bool("VPSTUDIO_QA_YES"))
        #expect(snapshot.bool("VPSTUDIO_QA_ON"))
        #expect(!snapshot.bool("VPSTUDIO_QA_ZERO"))
        #expect(!snapshot.bool("VPSTUDIO_QA_FALSE"))
        #expect(snapshot.bool("VPSTUDIO_QA_SPACED"))
        #expect(!snapshot.bool("VPSTUDIO_QA_MISSING"))
    }

    @Test
    func environmentSnapshotTrimsStringsAndParsesDoubles() {
        let snapshot = QARuntimeOptions.EnvironmentSnapshot([
            "VPSTUDIO_QA_STRING": "  value  ",
            "VPSTUDIO_QA_BLANK": "   ",
            "VPSTUDIO_QA_DOUBLE": "1.25",
            "VPSTUDIO_QA_SPACED_DOUBLE": " 1.25 ",
            "VPSTUDIO_QA_INVALID_DOUBLE": "nope"
        ])

        #expect(snapshot.string("VPSTUDIO_QA_STRING") == "value")
        #expect(snapshot.string("VPSTUDIO_QA_BLANK") == nil)
        #expect(snapshot.double("VPSTUDIO_QA_DOUBLE") == 1.25)
        #expect(snapshot.double("VPSTUDIO_QA_SPACED_DOUBLE") == 1.25)
        #expect(snapshot.double("VPSTUDIO_QA_INVALID_DOUBLE") == nil)
    }

    @Test
    func environmentSnapshotSplitsCommaAndNewlineLists() {
        let snapshot = QARuntimeOptions.EnvironmentSnapshot([
            "VPSTUDIO_QA_LIST": " one, two\nthree ,, \n four "
        ])

        #expect(snapshot.stringList("VPSTUDIO_QA_LIST") == ["one", "two", "three", "four"])
        #expect(snapshot.stringList("VPSTUDIO_QA_MISSING").isEmpty)
    }

    @Test
    func selectedTabParsesHumanReadableLaunchOverrides() {
        #expect(QARuntimeOptions.selectedTab(from: .init(["VPSTUDIO_QA_SELECTED_TAB": "Library"])) == .library)
        #expect(QARuntimeOptions.selectedTab(from: .init(["VPSTUDIO_QA_SELECTED_TAB": "Explore"])) == .search)
        #expect(QARuntimeOptions.selectedTab(from: .init(["VPSTUDIO_QA_SELECTED_TAB": "search"])) == .search)
        #expect(QARuntimeOptions.selectedTab(from: .init(["VPSTUDIO_QA_SELECTED_TAB": "not-a-tab"])) == nil)
    }

    @Test
    func navigationLayoutParsesVisualQaLaunchOverrides() {
        #expect(QARuntimeOptions.navigationLayout(from: .init(["VPSTUDIO_QA_NAVIGATION_LAYOUT": "sidebar"])) == .leftSidebar)
        #expect(QARuntimeOptions.navigationLayout(from: .init(["VPSTUDIO_QA_NAVIGATION_LAYOUT": "Left Sidebar"])) == .leftSidebar)
        #expect(QARuntimeOptions.navigationLayout(from: .init(["VPSTUDIO_QA_NAVIGATION_LAYOUT": "bottom tabs"])) == .bottomTabBar)
        #expect(QARuntimeOptions.navigationLayout(from: .init(["VPSTUDIO_QA_NAVIGATION_LAYOUT": "unknown"])) == nil)
    }

    @Test
    func absoluteURLRejectsRelativeOrHostlessValues() {
        #expect(QARuntimeOptions.absoluteURL(from: "https://cdn.example.com/movie.mp4")?.absoluteString == "https://cdn.example.com/movie.mp4")
        #expect(QARuntimeOptions.absoluteURL(from: "not a url") == nil)
        #expect(QARuntimeOptions.absoluteURL(from: "/local/file.mp4") == nil)
        #expect(QARuntimeOptions.absoluteURL(from: "file:///tmp/movie.mp4") == nil)
        #expect(QARuntimeOptions.absoluteURL(from: "file://localhost/tmp/movie.mp4") == nil)
        #expect(QARuntimeOptions.absoluteURL(from: "ftp://cdn.example.com/movie.mp4") == nil)
        #expect(QARuntimeOptions.absoluteURL(from: "http://127.0.0.1/movie.mp4") == nil)
    }

    @Test
    func publicMediaURLUsesProductionDirectStreamBoundary() {
        #expect(QARuntimeOptions.publicMediaURL(from: "https://cdn.example.com/movie.mp4")?.absoluteString == "https://cdn.example.com/movie.mp4")
        #expect(QARuntimeOptions.publicMediaURL(from: "file://localhost/tmp/movie.mp4") == nil)
        #expect(QARuntimeOptions.publicMediaURL(from: "ftp://cdn.example.com/movie.mp4") == nil)
        #expect(QARuntimeOptions.publicMediaURL(from: "http://127.0.0.1/movie.mp4") == nil)
        #expect(QARuntimeOptions.publicMediaURL(from: "http://169.254.169.254/latest/meta-data") == nil)
    }

    @Test
    func sampleURLsPreferExplicitURLListOverSingleFallback() throws {
        let snapshot = QARuntimeOptions.EnvironmentSnapshot([
            "VPSTUDIO_QA_SAMPLE_URLS": "https://cdn.example.com/one.mp4,\nnot a url, https://cdn.example.com/two.mp4",
            "VPSTUDIO_QA_SAMPLE_URL": "https://cdn.example.com/fallback.mp4"
        ])

        let urls = QARuntimeOptions.sampleURLs(from: snapshot)

        #expect(urls.map(\.absoluteString) == [
            "https://cdn.example.com/one.mp4",
            "https://cdn.example.com/two.mp4"
        ])
    }

    @Test
    func sampleURLsFallsBackToSingleURLWhenListIsEmpty() {
        let snapshot = QARuntimeOptions.EnvironmentSnapshot([
            "VPSTUDIO_QA_SAMPLE_URL": "https://cdn.example.com/fallback.mp4"
        ])

        #expect(QARuntimeOptions.sampleURLs(from: snapshot).map(\.absoluteString) == [
            "https://cdn.example.com/fallback.mp4"
        ])
    }

    @Test
    func sampleURLsFallsBackToSingleURLWhenConfiguredListHasNoValidURLs() {
        let snapshot = QARuntimeOptions.EnvironmentSnapshot([
            "VPSTUDIO_QA_SAMPLE_URLS": "not a url, /relative.mp4",
            "VPSTUDIO_QA_SAMPLE_URL": "https://cdn.example.com/fallback.mp4"
        ])

        #expect(QARuntimeOptions.sampleURLs(from: snapshot).map(\.absoluteString) == [
            "https://cdn.example.com/fallback.mp4"
        ])
    }

    @Test
    func sampleURLsReturnsEmptyWhenNoAbsoluteURLIsConfigured() {
        let snapshot = QARuntimeOptions.EnvironmentSnapshot([
            "VPSTUDIO_QA_SAMPLE_URLS": "not a url, /relative.mp4",
            "VPSTUDIO_QA_SAMPLE_URL": "also not a url"
        ])

        #expect(QARuntimeOptions.sampleURLs(from: snapshot).isEmpty)
    }

    @Test
    func sampleURLsRejectPrivateAndNonHTTPURLsBeforeFallback() {
        let snapshot = QARuntimeOptions.EnvironmentSnapshot([
            "VPSTUDIO_QA_SAMPLE_URLS": "file://localhost/tmp/movie.mp4, http://10.0.0.5/movie.mp4",
            "VPSTUDIO_QA_SAMPLE_URL": "https://cdn.example.com/fallback.mp4"
        ])

        #expect(QARuntimeOptions.sampleURLs(from: snapshot).map(\.absoluteString) == [
            "https://cdn.example.com/fallback.mp4"
        ])
    }

    @Test
    func debridFixtureEquatableIncludesServiceURLsAndFileName() throws {
        let url = try #require(URL(string: "https://cdn.example.com/movie.mp4"))
        let fixture = QADebridFixture(
            hash: "abcdef",
            serviceType: .realDebrid,
            streamURLs: [url],
            fileName: "Movie.mp4"
        )

        #expect(fixture == QADebridFixture(
            hash: "abcdef",
            serviceType: .realDebrid,
            streamURLs: [url],
            fileName: "Movie.mp4"
        ))
        #expect(fixture != QADebridFixture(
            hash: "abcdef",
            serviceType: .allDebrid,
            streamURLs: [url],
            fileName: "Movie.mp4"
        ))
    }

    @Test
    func debridFixtureRequiresHashAndAtLeastOneValidURL() {
        #expect(QARuntimeOptions.debridFixture(from: .init([
            "VPSTUDIO_QA_DEBRID_FIXTURE_URLS": "https://cdn.example.com/movie.mp4"
        ])) == nil)
        #expect(QARuntimeOptions.debridFixture(from: .init([
            "VPSTUDIO_QA_DEBRID_FIXTURE_HASH": "ABCDEF",
            "VPSTUDIO_QA_DEBRID_FIXTURE_URLS": "not a url"
        ])) == nil)
        #expect(QARuntimeOptions.debridFixture(from: .init([
            "VPSTUDIO_QA_DEBRID_FIXTURE_HASH": "ABCDEF",
            "VPSTUDIO_QA_DEBRID_FIXTURE_URLS": "file://localhost/tmp/movie.mp4, http://192.168.1.4/movie.mp4"
        ])) == nil)
    }

    @Test
    func debridFixtureNormalizesHashDefaultsServiceAndFileName() throws {
        let fixture = try #require(QARuntimeOptions.debridFixture(from: .init([
            "VPSTUDIO_QA_DEBRID_FIXTURE_HASH": "ABCDEF123456",
            "VPSTUDIO_QA_DEBRID_FIXTURE_URLS": "https://cdn.example.com/movie.mp4"
        ])))

        #expect(fixture.hash == "abcdef123456")
        #expect(fixture.serviceType == .realDebrid)
        #expect(fixture.fileName == "QA.Debrid.abcdef12.mp4")
        #expect(fixture.streamURLs.map(\.absoluteString) == ["https://cdn.example.com/movie.mp4"])
    }

    @Test
    func debridFixtureUsesConfiguredServiceFileNameAndSkipsInvalidURLs() throws {
        let fixture = try #require(QARuntimeOptions.debridFixture(from: .init([
            "VPSTUDIO_QA_DEBRID_FIXTURE_HASH": "ABCDEF123456",
            "VPSTUDIO_QA_DEBRID_FIXTURE_SERVICE": DebridServiceType.allDebrid.rawValue,
            "VPSTUDIO_QA_DEBRID_FIXTURE_FILE_NAME": "Configured.mkv",
            "VPSTUDIO_QA_DEBRID_FIXTURE_URLS": "not a url, https://cdn.example.com/movie.mkv"
        ])))

        #expect(fixture.serviceType == .allDebrid)
        #expect(fixture.fileName == "Configured.mkv")
        #expect(fixture.streamURLs.map(\.absoluteString) == ["https://cdn.example.com/movie.mkv"])
    }

    @Test
    func debridFixtureFallsBackToRealDebridForUnknownConfiguredService() throws {
        let fixture = try #require(QARuntimeOptions.debridFixture(from: .init([
            "VPSTUDIO_QA_DEBRID_FIXTURE_HASH": "ABCDEF123456",
            "VPSTUDIO_QA_DEBRID_FIXTURE_SERVICE": "unknown-service",
            "VPSTUDIO_QA_DEBRID_FIXTURE_URLS": "https://cdn.example.com/movie.mp4"
        ])))

        #expect(fixture.serviceType == .realDebrid)
    }

    @Test
    func syntheticTorrentMirrorsDebridFixtureMetadata() throws {
        let torrent = try #require(QARuntimeOptions.syntheticTorrent(from: .init([
            "VPSTUDIO_QA_DEBRID_FIXTURE_HASH": "ABCDEF123456",
            "VPSTUDIO_QA_DEBRID_FIXTURE_SERVICE": DebridServiceType.torBox.rawValue,
            "VPSTUDIO_QA_DEBRID_FIXTURE_URLS": "https://cdn.example.com/movie.mp4",
            "VPSTUDIO_QA_SYNTHETIC_TORRENT_TITLE": "Fixture Title"
        ])))

        #expect(torrent.infoHash == "abcdef123456")
        #expect(torrent.title == "Fixture Title")
        #expect(torrent.isCached)
        #expect(torrent.cachedOnService == DebridServiceType.torBox.rawValue)
    }

    @Test
    func syntheticTorrentFallsBackToFixtureFileNameAndRequiresFixture() throws {
        #expect(QARuntimeOptions.syntheticTorrent(from: .init([:])) == nil)

        let torrent = try #require(QARuntimeOptions.syntheticTorrent(from: .init([
            "VPSTUDIO_QA_DEBRID_FIXTURE_HASH": "ABCDEF123456",
            "VPSTUDIO_QA_DEBRID_FIXTURE_URLS": "https://cdn.example.com/movie.mp4"
        ])))

        #expect(torrent.title == "QA.Debrid.abcdef12.mp4")
        #expect(torrent.indexerName == "QA Debrid Fixture")
        #expect(torrent.seeders == 42)
        #expect(torrent.leechers == 3)
    }

    @Test
    func testScreenRawValueReadsTrimmedDirectAndSimctlInputs() {
        #expect(QARuntimeOptions.testScreenRawValue(from: .init([
            "VPSTUDIO_QA_TEST_SCREEN": "  player  "
        ])) == "player")
        #expect(QARuntimeOptions.testScreenRawValue(from: .init([
            "SIMCTL_CHILD_VPSTUDIO_QA_TEST_SCREEN": "search-results"
        ])) == "search-results")
        #expect(QARuntimeOptions.testScreenRawValue(from: .init([
            "VPSTUDIO_QA_TEST_SCREEN": "   "
        ])) == nil)
    }

    @Test
    func suppressQuickStartPromptReadsFlagAndTestScreenInputs() {
        #expect(QARuntimeOptions.suppressQuickStartPrompt(from: .init([
            "VPSTUDIO_QA_SUPPRESS_QUICK_START": "true"
        ])))
        #expect(QARuntimeOptions.suppressQuickStartPrompt(from: .init([
            "SIMCTL_CHILD_VPSTUDIO_QA_SUPPRESS_QUICK_START": "1"
        ])))
        #expect(QARuntimeOptions.suppressQuickStartPrompt(from: .init([
            "VPSTUDIO_QA_SUPPRESS_QUICK_START_PROMPT": "yes"
        ])))
        #expect(QARuntimeOptions.suppressQuickStartPrompt(from: .init([
            "SIMCTL_CHILD_VPSTUDIO_QA_SUPPRESS_QUICK_START_PROMPT": "true"
        ])))
        #expect(QARuntimeOptions.suppressQuickStartPrompt(from: .init([
            "VPSTUDIO_QA_TEST_SCREEN": "player"
        ])))
        #expect(QARuntimeOptions.suppressQuickStartPrompt(from: .init([:])) == false)
    }

    @Test
    func staticOptionsAreSafeToReadWhenEnvironmentIsAbsent() {
        _ = QARuntimeOptions.isEnabled
        _ = QARuntimeOptions.searchQuery
        _ = QARuntimeOptions.autoSubmitSearchQuery
        _ = QARuntimeOptions.postSubmitDraftQuery
        _ = QARuntimeOptions.postSubmitDraftDelaySeconds
        _ = QARuntimeOptions.preferredResultTitle
        _ = QARuntimeOptions.autoOpenFirstSearchResult
        _ = QARuntimeOptions.scrollDebug
        _ = QARuntimeOptions.autoOpenSearchFilterSheet
        _ = QARuntimeOptions.autoApplySearchFilterSheet
        _ = QARuntimeOptions.autoSelectFilterGenre
        _ = QARuntimeOptions.autoSelectMoodCard
        _ = QARuntimeOptions.selectedSeason
        _ = QARuntimeOptions.selectedEpisode
        _ = QARuntimeOptions.libraryList
        _ = QARuntimeOptions.autoAddWatchlist
        _ = QARuntimeOptions.autoAddFavorites
        _ = QARuntimeOptions.autoRemoveWatchlist
        _ = QARuntimeOptions.autoRemoveFavorites
        _ = QARuntimeOptions.sampleURL
        _ = QARuntimeOptions.sampleURLs
        _ = QARuntimeOptions.sampleRefreshURL
        _ = QARuntimeOptions.sampleRefreshSignalURL
        _ = QARuntimeOptions.autoQueueSampleDownload
        _ = QARuntimeOptions.autoPlaySample
        _ = QARuntimeOptions.debridFixture
        _ = QARuntimeOptions.autoPlaySyntheticTorrent
        _ = QARuntimeOptions.syntheticTorrent
        _ = QARuntimeOptions.downloadAction
        _ = QARuntimeOptions.playerAutoCloseAfterSeconds
        _ = QARuntimeOptions.playerAspectRatioSelection
        _ = QARuntimeOptions.showAspectRatioBadge
        _ = QARuntimeOptions.playerAppleEnvironmentMode
        _ = QARuntimeOptions.autoOpenResetSheet
        _ = QARuntimeOptions.autoExecuteReset
        _ = QARuntimeOptions.traktRefreshFixturePath
        _ = QARuntimeOptions.traktRefreshDelaySeconds
        _ = QARuntimeOptions.forceCompactNavScale
        _ = QARuntimeOptions.testScreenRawValue
        _ = QARuntimeOptions.suppressQuickStartPrompt
        _ = QARuntimeOptions.setupAutoAdvance
        _ = QARuntimeOptions.setupOMDbApiKey
        _ = QARuntimeOptions.setupTMDbApiKey
        _ = QARuntimeOptions.setupPreferredQuality
        _ = QARuntimeOptions.setupSubtitleLanguage
    }
}
