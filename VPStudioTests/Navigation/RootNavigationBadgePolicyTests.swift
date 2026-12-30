import Foundation
import Testing
@testable import VPStudio

@Suite("RootNavigationBadgePolicy")
struct RootNavigationBadgePolicyTests {
    @Test
    func eachTabAnnouncesOnlyItsOwnActionableCount() {
        func value(_ tab: SidebarTab, downloads: Int = 6, warnings: Int = 5, calendar: Int = 4) -> String {
            TabBadgePolicy.accessibilityValue(for: tab, calendarNewEpisodeCount: calendar,
                activeDownloadCount: downloads, settingsWarningCount: warnings)
        }
        #expect(value(.downloads, downloads: 1) == "1 active download")
        #expect(value(.downloads, downloads: 105) == "105 active downloads")
        #expect(value(.downloads, downloads: 0).isEmpty)
        #expect(value(.downloads, downloads: -1).isEmpty)
        #expect(value(.settings, warnings: 1) == "1 configuration warning")
        #expect(value(.settings) == "5 configuration warnings")
        #expect(value(.settings, warnings: 0).isEmpty)
        #expect(value(.settings, warnings: -1).isEmpty)
        #expect(value(.calendar) == "4 new episodes")
        #expect(value(.library).isEmpty && value(.discover).isEmpty)
    }

    @Test
    func countOnlyQueryMatchesQueueAcrossStatusesAndLeavesAllRecordsIntact() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try DatabaseManager(path: folder.appendingPathComponent("badges.sqlite").path)
        try await database.migrate()
        let manager = DownloadManager(database: database, downloadsDirectory: folder, resumePersistedDownloadsOnInit: false)

        #expect(try await database.activeDownloadCount() == 0)
        for index in 0..<700 {
            let status = index < DownloadStatus.allCases.count ? DownloadStatus.allCases[index] : .completed
            let name = "Fixture-\(index).mp4"
            let path = folder.appendingPathComponent(name)
            if status == .completed, index.isMultiple(of: 5) { try Data([1, 2, 3]).write(to: path) }
            var task = DownloadTask(mediaId: "movie-\(index)", streamURL: "https://example.com/fixture.mp4",
                                    fileName: name, status: status)
            if status == .completed { task.destinationPath = path.path }
            try await database.saveDownloadTask(task)
        }
        let original = try await database.fetchDownloadTasks()
        let reference = try await manager.listDownloads()
        let expected = RootNavigationBadgePolicy.activeDownloadCount(from: reference)
        #expect(expected == 3)
        #expect(try await database.activeDownloadCount() == expected)
        #expect(reference.filter { $0.status == .completed && $0.destinationPath == nil }.count > 500)

        // An identical warm fixture for both real read paths. No timing
        // assertions: test runners, disk caches and simulator load can vary.
        let clock = ContinuousClock()
        func microseconds(since start: ContinuousClock.Instant) -> Int64 {
            let elapsed = start.duration(to: clock.now).components
            return elapsed.seconds * 1_000_000 + elapsed.attoseconds / 1_000_000_000_000
        }
        var queueTimes: [Int64] = [], countTimes: [Int64] = []
        for _ in 0..<9 {
            let queueStart = clock.now
            let queue = try await manager.listDownloads()
            queueTimes.append(microseconds(since: queueStart))
            #expect(queue.count == 700)
            let countStart = clock.now
            let count = try await database.activeDownloadCount()
            countTimes.append(microseconds(since: countStart))
            #expect(count == expected)
        }
        print("QA_BADGE_WARM_700 medianQueueUs=\(queueTimes.sorted()[4]) medianCountUs=\(countTimes.sorted()[4])")
        #expect(try await database.fetchDownloadTasks() == original)
        var paused = try #require(original.first { $0.status == .paused })
        paused.status = .downloading
        try await database.saveDownloadTask(paused)
        #expect(try await database.activeDownloadCount() == expected + 1)
    }

    @MainActor
    @Test
    func settingsBadgeRetainsTheExistingWarningRulesWithoutLoadingOptionalFeatures() async throws {
        let database = try DatabaseManager(inMemoryNamed: "root-badges-\(UUID())")
        try await database.migrate()
        let secrets = BadgeSecretStore()
        let settings = SettingsManager(database: database, secretStore: secrets)
        let state = AppState(database: database, secretStore: secrets, settingsManager: settings)
        try await database.saveDebridConfig(.init(serviceType: .realDebrid, apiTokenRef: "fixture", isActive: false))
        try await database.saveDebridConfig(.init(serviceType: .torBox, apiTokenRef: "fixture", isActive: true))
        let configs = try await database.fetchAllIndexerConfigs()
        for var config in configs {
            config.isActive = false
            try await database.saveIndexerConfig(config)
        }
        try await settings.setString(key: SettingsKeys.defaultAIProvider, value: AIProviderKind.ollama.rawValue)
        var expected = SettingsStatusSnapshot()
        expected.activeDebridCount = 1
        expected.aiProvider = .ollama
        #expect(try await RootNavigationBadgePolicy.readSettingsWarningCount(in: state)
            == RootNavigationBadgePolicy.settingsWarningCount(from: expected))

        try await settings.setString(key: SettingsKeys.omdbApiKey, value: "omdb-fixture")
        try await settings.setString(key: SettingsKeys.openSubtitlesApiKey, value: "subtitle-fixture")
        await secrets.rejectingSubtitleReads()
        expected.hasMetadataKey = true
        #expect(try await RootNavigationBadgePolicy.readSettingsWarningCount(in: state)
            == RootNavigationBadgePolicy.settingsWarningCount(from: expected))
        #expect(await secrets.rejectedSubtitleReads == 0)
    }

    @MainActor
    @Test
    func returnKeepsLastCountAndCoalescesBurstBeforeCommittingNewBadge() async {
        let badge = RootNavigationBadgeCount()
        func value() -> String {
            TabBadgePolicy.accessibilityValue(for: .downloads, calendarNewEpisodeCount: 0,
                activeDownloadCount: badge.value)
        }
        await badge.request { 4 }.value
        let gate = BadgeReadGate()
        let old = badge.request { await gate.read() }
        await gate.waitUntilStarted()
        var committedReads = 0
        for count in 5...8 {
            _ = badge.request { committedReads += 1; return count }
        }
        #expect(badge.value == 4)
        #expect(value() == "4 active downloads")
        gate.finish(1)
        await old.value
        #expect(committedReads == 1 && badge.value == 8)
        #expect(value() == "8 active downloads")
        await badge.request { throw CocoaError(.fileReadUnknown) }.value
        #expect(badge.value == 8)
    }

    @MainActor
    @Test
    func resetRejectsAReadThatReturnsAfterNewStateIsPublished() async {
        let badge = RootNavigationBadgeCount()
        let gate = BadgeReadGate()
        let old = badge.request { await gate.read() }
        await gate.waitUntilStarted()
        badge.reset()
        #expect(badge.value == 0)
        await badge.request { 1 }.value
        gate.finish(90)
        await old.value
        #expect(badge.value == 1)
    }

    @Test
    func activeDownloadCountCountsOnlyInFlightTasks() {
        let tasks = [
            DownloadTask(
                mediaId: "movie-1",
                streamURL: "https://example.com/one.mkv",
                fileName: "one.mkv",
                status: .queued
            ),
            DownloadTask(
                mediaId: "movie-2",
                streamURL: "https://example.com/two.mkv",
                fileName: "two.mkv",
                status: .downloading
            ),
            DownloadTask(
                mediaId: "movie-3",
                streamURL: "https://example.com/three.mkv",
                fileName: "three.mkv",
                status: .completed
            ),
            DownloadTask(
                mediaId: "movie-4",
                streamURL: "https://example.com/four.mkv",
                fileName: "four.mkv",
                status: .failed
            ),
        ]

        #expect(RootNavigationBadgePolicy.activeDownloadCount(from: tasks) == 2)
    }

    @Test
    func activeDownloadCountReturnsZeroForEmptyOrTerminalOnlyTasks() {
        #expect(RootNavigationBadgePolicy.activeDownloadCount(from: []) == 0)

        let terminalTasks = [
            DownloadTask(
                mediaId: "movie-1",
                streamURL: "https://example.com/one.mkv",
                fileName: "one.mkv",
                status: .completed
            ),
            DownloadTask(
                mediaId: "movie-2",
                streamURL: "https://example.com/two.mkv",
                fileName: "two.mkv",
                status: .cancelled
            ),
            DownloadTask(
                mediaId: "movie-3",
                streamURL: "https://example.com/three.mkv",
                fileName: "three.mkv",
                status: .failed
            )
        ]

        #expect(RootNavigationBadgePolicy.activeDownloadCount(from: terminalTasks) == 0)
    }

    @Test
    func settingsWarningCountMatchesTheCurrentStatusSnapshot() {
        var snapshot = SettingsStatusSnapshot()
        snapshot.activeDebridCount = 1
        snapshot.activeIndexerCount = 1
        snapshot.hasMetadataKey = false
        snapshot.aiProvider = .openAI
        snapshot.hasOpenAIKey = true
        snapshot.hasTraktCredentials = true
        snapshot.hasSimklCredentials = true
        snapshot.hasOpenSubtitlesKey = true
        snapshot.environmentAssetCount = 1
        snapshot.hasOllamaEndpoint = false
        snapshot.isLocalAIEnabled = false
        snapshot.hasUsableLocalModel = false

        #expect(RootNavigationBadgePolicy.settingsWarningCount(from: snapshot) == 1)
    }

    @Test
    func settingsWarningCountIsZeroForFullyConfiguredSnapshot() {
        var snapshot = SettingsStatusSnapshot()
        snapshot.activeDebridCount = 2
        snapshot.activeIndexerCount = 3
        snapshot.hasMetadataKey = true
        snapshot.aiProvider = .openAI
        snapshot.hasOpenAIKey = true
        snapshot.hasOllamaEndpoint = false
        snapshot.hasTraktCredentials = true
        snapshot.hasTraktConnection = true
        snapshot.hasOpenSubtitlesKey = true
        snapshot.environmentAssetCount = 1

        #expect(RootNavigationBadgePolicy.settingsWarningCount(from: snapshot) == 0)
    }
}

private actor BadgeSecretStore: SecretStore {
    private var values: [String: String] = [:]
    private var rejectSubtitles = false
    private(set) var rejectedSubtitleReads = 0

    func rejectingSubtitleReads() { rejectSubtitles = true }
    func setSecret(_ value: String, for key: String) async throws { values[key] = value }
    func getSecret(for key: String) async throws -> String? {
        if rejectSubtitles, key == SecretKey.setting(SettingsKeys.openSubtitlesApiKey) {
            rejectedSubtitleReads += 1
            throw CocoaError(.fileReadNoPermission)
        }
        return values[key]
    }
    func deleteSecret(for key: String) async throws { values[key] = nil }
    func deleteAllSecrets() async throws { values.removeAll() }
}

@MainActor
private final class BadgeReadGate {
    private var started: CheckedContinuation<Void, Never>?
    private var held: CheckedContinuation<Int, Never>?

    func read() async -> Int {
        await withCheckedContinuation { continuation in
            held = continuation
            started?.resume()
            started = nil
        }
    }

    func waitUntilStarted() async {
        if held != nil { return }
        await withCheckedContinuation { started = $0 }
    }

    func finish(_ count: Int) {
        held?.resume(returning: count)
        held = nil
    }
}
