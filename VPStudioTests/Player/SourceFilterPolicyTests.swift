import Foundation
import GRDB
import Testing
@testable import VPStudio

@Suite("SourceFilterPolicy")
struct SourceFilterPolicyTests {
    @Test func dataSaverMatchesKnownMetadataCeilingsWithoutInventingUnknownValues() {
        var options = SourceFilterOptions.default
        options.dataSaverEnabled = true
        let boundary = Fixtures.torrent(hash: "boundary", title: "Controlled source", quality: .hd720p, sizeBytes: 5 * 1_073_741_824)
        var overSize = boundary; overSize.infoHash = "size"; overSize.sizeBytes += 1
        let overQuality = Fixtures.torrent(hash: "quality", title: "Controlled source", quality: .hd1080p, sizeBytes: 1)
        let unknown = Fixtures.torrent(hash: "unknown", title: "Controlled source", quality: .unknown, sizeBytes: 0)
        #expect(SourceFilterPolicy.filtered([boundary, overSize, overQuality, unknown], options: options)
            .map(\.infoHash) == ["boundary", "unknown"])
        #expect(options.maximumSizeBytes == Int64(5) * 1_073_741_824)
        #expect(options.effectiveMaximumQuality == .hd720p)
    }

    @Test func saverOnlyTightensAndOffRestoresOriginalLimits() {
        var options = SourceFilterPreset.custom.defaultOptions
        options.maximumSizeGB = 1.5
        options.maximumQuality = .sd480p
        options.dataSaverEnabled = true
        #expect(options.effectiveMaximumSizeGB == 1.5)
        #expect(options.effectiveMaximumQuality == .sd480p)
        options.maximumSizeGB = 100
        options.maximumQuality = .uhd4k
        #expect(options.effectiveMaximumSizeGB == 5)
        #expect(options.effectiveMaximumQuality == .hd720p)
        options.dataSaverEnabled = false
        #expect(options.effectiveMaximumSizeGB == 100)
        #expect(options.effectiveMaximumQuality == .uhd4k)
    }

    @Test(arguments: SourceFilterPreset.allCases)
    func globalCapsApplyAcrossEveryPreset(preset: SourceFilterPreset) {
        let options = SourceFilterOptions.fromStoredValues(
            presetRawValue: preset.rawValue, hideConfirmedDownloads: nil, hideCamSources: nil,
            minimumSeedersRawValue: nil, maximumSizeGBRawValue: nil, minimumQualityRawValue: nil,
            dataSaverEnabled: true, maximumQualityRawValue: " 480p "
        )
        #expect(options.dataSaverEnabled)
        #expect(options.effectiveMaximumQuality == .sd480p)
        #expect(options.effectiveMaximumSizeGB == 5)
        #expect(options.activeDescriptions.contains("Data Saver"))
        #expect((options.qualityConflictDescription != nil) == (preset == .cinema))
    }

    @Test func finiteSizeValidationPreservesStricterFractionsAndNeverTraps() {
        for raw in ["nan", "inf", "-inf", "-2", "bad"] {
            let options = SourceFilterOptions.fromStoredValues(
                presetRawValue: "custom", hideConfirmedDownloads: nil, hideCamSources: nil,
                minimumSeedersRawValue: nil, maximumSizeGBRawValue: raw, minimumQualityRawValue: nil,
                maximumQualityRawValue: "unknown")
            #expect(options.maximumSizeBytes == nil)
            #expect(options.effectiveMaximumQuality == nil)
        }
        var options = SourceFilterOptions.default
        options.maximumSizeGB = 0.25
        #expect(options.maximumSizeBytes == 268_435_456)
        options.maximumSizeGB = .greatestFiniteMagnitude
        #expect(options.maximumSizeBytes == Int64(500) * 1_073_741_824)
        options.maximumSizeGB = .nan
        #expect(options.maximumSizeBytes == nil)
    }

    @Test func legacyCodableAndNewCapsRoundTrip() throws {
        var old = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(SourceFilterOptions.default)) as? [String: Any])
        old.removeValue(forKey: "dataSaverEnabled")
        old.removeValue(forKey: "maximumQuality")
        old.removeValue(forKey: "instantStreamsOnly")
        #expect(try JSONDecoder().decode(SourceFilterOptions.self, from: JSONSerialization.data(withJSONObject: old)) == .default)
        var options = SourceFilterPreset.compact.defaultOptions
        options.instantStreamsOnly = true
        options.dataSaverEnabled = true; options.maximumQuality = .sd
        #expect(try JSONDecoder().decode(SourceFilterOptions.self, from: JSONEncoder().encode(options)) == options)
    }

    @Test func databaseLoaderSharesCapsWithAutomaticPreferences() async throws {
        let database = try DatabaseManager(inMemoryNamed: "source-caps-\(UUID().uuidString)")
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.dataSaverEnabled, value: true)
        try await settings.setString(key: SettingsKeys.sourceFilterPreset, value: "custom")
        try await settings.setString(key: SettingsKeys.sourceFilterMaximumSizeGB, value: "2.5")
        try await settings.setString(key: SettingsKeys.sourceFilterMaximumQuality, value: "480p")
        let filters = try await SourceFilterOptions.load(settings: settings)
        #expect(filters == (try await PlayerSourcePreferences.load(settings: settings)).filters)
        #expect(filters.effectiveMaximumSizeGB == 2.5)
        #expect(filters.effectiveMaximumQuality == .sd480p)
        var next = SourceFilterPreset.custom.defaultOptions
        next.maximumSizeGB = 0.5; next.maximumQuality = .sd
        next.minimumSeeders = 17; next.hideCamSources = false
        try await settings.saveSourceFilterOptions(next)
        #expect(try await SourceFilterOptions.load(settings: settings) == next)
        #expect(try await database.getSetting(key: SettingsKeys.sourceFilterMaximumSizeGB) == "0.5")
        #expect(try await database.getSetting(key: SettingsKeys.sourceFilterMinimumSeeders) == "17")
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await SourceFilterOptions.load(settings: settings)
        }
        await #expect(throws: CancellationError.self) { _ = try await cancelled.value }
    }

    @Test func failedAtomicSaveRollsBackAndExplicitRetryRecoversWithoutRestart() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("caps.sqlite").path
        let database = try DatabaseManager(path: path)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        try await settings.setString(key: "unrelated_fixture_preference", value: "preserved")
        try await settings.saveSourceFilterOptions(.default)
        let writer = try DatabaseQueue(path: path)
        try await writer.write { db in
            try db.execute(sql: "CREATE TRIGGER fail_caps BEFORE INSERT ON app_settings WHEN NEW.key = 'source_filter_maximum_quality' BEGIN SELECT RAISE(ABORT, 'controlled source settings failure'); END")
        }
        var desired = SourceFilterPreset.custom.defaultOptions
        desired.instantStreamsOnly = true
        desired.dataSaverEnabled = true; desired.maximumSizeGB = 1.5; desired.maximumQuality = .sd480p
        await #expect(throws: (any Error).self) { try await settings.saveSourceFilterOptions(desired) }
        #expect(SourceFilterOptions.fromStorage(try await database.sourceFilterSettings()) == .default)
        await #expect(throws: (any Error).self) { _ = try await SourceFilterOptions.load(settings: settings) }
        try await writer.write { db in try db.execute(sql: "DROP TRIGGER fail_caps") }
        try await settings.retryFailedSourceFilterSave()
        #expect(try await SourceFilterOptions.load(settings: settings) == desired)
        #expect(try await settings.getString(key: "unrelated_fixture_preference") == "preserved")
    }

    @Test
    func instantPresetHidesOnlyConfirmedUncachedResults() {
        var unknown = Fixtures.torrent(hash: "unknown", title: "Movie.1080p")
        unknown.cacheAvailability = .unknown

        var notCached = Fixtures.torrent(hash: "download", title: "Movie.1080p")
        notCached.cacheAvailability = .notCached

        let cached = Fixtures.torrent(hash: "cached", title: "Movie.1080p", cached: true)

        let filtered = SourceFilterPolicy.filtered(
            [unknown, notCached, cached],
            options: SourceFilterPreset.instant.defaultOptions
        )

        #expect(filtered.map(\.infoHash) == ["unknown", "cached"])
    }

    @Test
    func cinemaPresetRequires1080pAndSeederFloor() {
        let hdWithSeeders = Fixtures.torrent(hash: "hd", title: "Movie.1080p", quality: .hd1080p, seeders: 5)
        let lowQuality = Fixtures.torrent(hash: "low", title: "Movie.720p", quality: .hd720p, seeders: 20)
        let weakSwarm = Fixtures.torrent(hash: "weak", title: "Movie.2160p", quality: .uhd4k, seeders: 4)

        let filtered = SourceFilterPolicy.filtered(
            [hdWithSeeders, lowQuality, weakSwarm],
            options: SourceFilterPreset.cinema.defaultOptions
        )

        #expect(filtered.map(\.infoHash) == ["hd"])
    }

    @Test
    func compactPresetHidesLargeCamAndSeedlessSources() {
        let fit = Fixtures.torrent(
            hash: "fit",
            title: "Movie.1080p.WEB-DL",
            source: .webDL,
            seeders: 1,
            sizeBytes: 8 * 1_073_741_824
        )
        let tooLarge = Fixtures.torrent(
            hash: "large",
            title: "Movie.1080p.WEB-DL",
            source: .webDL,
            seeders: 10,
            sizeBytes: 20 * 1_073_741_824
        )
        let cam = Fixtures.torrent(hash: "cam", title: "Movie.CAM", source: .cam, seeders: 10)
        let seedless = Fixtures.torrent(hash: "seedless", title: "Movie.1080p", seeders: 0)

        let filtered = SourceFilterPolicy.filtered(
            [fit, tooLarge, cam, seedless],
            options: SourceFilterPreset.compact.defaultOptions
        )

        #expect(filtered.map(\.infoHash) == ["fit"])
    }

    @Test
    func customStoredValuesClampOutOfRangeNumbers() {
        let options = SourceFilterOptions.fromStoredValues(
            presetRawValue: SourceFilterPreset.custom.rawValue,
            hideConfirmedDownloads: true,
            hideCamSources: false,
            minimumSeedersRawValue: "999",
            maximumSizeGBRawValue: "500",
            minimumQualityRawValue: VideoQuality.hd720p.rawValue
        )

        #expect(options.hideConfirmedDownloads)
        #expect(options.hideCamSources == false)
        #expect(options.minimumSeeders == 500)
        #expect(options.maximumSizeGB == 500)
        #expect(options.minimumQuality == .hd720p)
    }

    @Test
    func presetMetadataAndDefaultsStayUserFacing() {
        #expect(SourceFilterPreset.allCases.map(\.displayName) == [
            "Balanced",
            "Instant",
            "Cinema",
            "Compact",
            "Custom"
        ])
        #expect(SourceFilterPreset.allCases.map(\.id) == [
            "balanced",
            "instant",
            "cinema",
            "compact",
            "custom"
        ])
        #expect(SourceFilterPreset.allCases.allSatisfy { !$0.summary.isEmpty })

        #expect(SourceFilterPreset.balanced.defaultOptions.activeDescriptions == ["No CAM"])
        #expect(SourceFilterPreset.instant.defaultOptions.activeDescriptions == ["Hide confirmed downloads", "No CAM"])
        #expect(SourceFilterPreset.cinema.defaultOptions.activeDescriptions == ["No CAM", "5+ seeders", "1080p+"])
        #expect(SourceFilterPreset.compact.defaultOptions.activeDescriptions == ["No CAM", "1+ seeders", "12 GB max"])
        #expect(SourceFilterPreset.custom.defaultOptions.activeDescriptions == ["No CAM"])
    }

    @Test
    func nonCustomStoredValuesIgnoreManualOverridesAndInvalidPresetFallsBackToBalanced() {
        let instant = SourceFilterOptions.fromStoredValues(
            presetRawValue: SourceFilterPreset.instant.rawValue,
            hideConfirmedDownloads: false,
            hideCamSources: false,
            minimumSeedersRawValue: "500",
            maximumSizeGBRawValue: "1",
            minimumQualityRawValue: VideoQuality.uhd4k.rawValue
        )
        let invalidPreset = SourceFilterOptions.fromStoredValues(
            presetRawValue: "unknown-preset",
            hideConfirmedDownloads: true,
            hideCamSources: false,
            minimumSeedersRawValue: "500",
            maximumSizeGBRawValue: "1",
            minimumQualityRawValue: VideoQuality.uhd4k.rawValue
        )

        #expect(instant == SourceFilterPreset.instant.defaultOptions)
        #expect(invalidPreset == SourceFilterPreset.balanced.defaultOptions)
    }

    @Test
    func customStoredValuesClampAndNormalizeInvalidInputs() {
        let options = SourceFilterOptions.fromStoredValues(
            presetRawValue: SourceFilterPreset.custom.rawValue,
            hideConfirmedDownloads: nil,
            hideCamSources: nil,
            minimumSeedersRawValue: " -4 ",
            maximumSizeGBRawValue: " 0 ",
            minimumQualityRawValue: VideoQuality.unknown.rawValue
        )
        let emptyQuality = SourceFilterOptions.fromStoredValues(
            presetRawValue: SourceFilterPreset.custom.rawValue,
            hideConfirmedDownloads: nil,
            hideCamSources: nil,
            minimumSeedersRawValue: "not-a-number",
            maximumSizeGBRawValue: "1.5",
            minimumQualityRawValue: "   "
        )
        let invalidQuality = SourceFilterOptions.fromStoredValues(
            presetRawValue: SourceFilterPreset.custom.rawValue,
            hideConfirmedDownloads: nil,
            hideCamSources: nil,
            minimumSeedersRawValue: nil,
            maximumSizeGBRawValue: nil,
            minimumQualityRawValue: "dvd-rip"
        )

        #expect(options.hideConfirmedDownloads == false)
        #expect(options.hideCamSources)
        #expect(options.minimumSeeders == 0)
        #expect(options.maximumSizeGB == nil)
        #expect(options.maximumSizeBytes == nil)
        #expect(options.minimumQuality == nil)
        #expect(emptyQuality.maximumSizeGB == 1.5)
        #expect(emptyQuality.maximumSizeBytes == 1_610_612_736)
        #expect(emptyQuality.activeDescriptions == ["No CAM", "1.5 GB max"])
        #expect(invalidQuality.minimumQuality == nil)
    }

    @Test
    func shouldKeepAllowsUnknownQualityButRejectsKnownLowerQuality() {
        let unknownQuality = Fixtures.torrent(hash: "unknown-quality", title: "Movie", quality: .unknown, seeders: 10)
        let lowerQuality = Fixtures.torrent(hash: "lower-quality", title: "Movie.720p", quality: .hd720p, seeders: 10)
        let options = SourceFilterOptions(
            preset: .custom,
            hideConfirmedDownloads: false,
            hideCamSources: false,
            minimumSeeders: 0,
            maximumSizeGB: nil,
            minimumQuality: .hd1080p
        )

        #expect(SourceFilterPolicy.shouldKeep(unknownQuality, options: options))
        #expect(SourceFilterPolicy.shouldKeep(lowerQuality, options: options) == false)
    }
}
