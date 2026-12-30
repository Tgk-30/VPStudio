import Foundation
import GRDB
import os
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@Suite("Player Settings Diagnostics Toggle")
struct PlayerSettingsDiagnosticsToggleTests {
    @Test
    func settingsKeysExposeRuntimeDiagnosticsFlag() {
        #expect(SettingsKeys.runtimeDiagnosticsEnabled == "runtime_diagnostics_enabled")
    }

    @Test
    func loadingPlaybackSettingsDoesNotWriteOrReplaceSavedValuesAfterAReadFailure() async throws {
        let database = try DatabaseManager(inMemoryNamed: "player-settings-readback-\(UUID())")
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        try await settings.setString(key: SettingsKeys.preferredQuality, value: VideoQuality.uhd4k.rawValue)
        try await settings.setString(key: SettingsKeys.externalPlayerApp, value: ExternalPlayerApp.infuse.rawValue)
        try await settings.setBool(key: SettingsKeys.autoPlayNext, value: false)
        try await settings.setBool(key: SettingsKeys.runtimeDiagnosticsEnabled, value: true)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        var filters = SourceFilterPreset.custom.defaultOptions
        filters.dataSaverEnabled = true
        filters.maximumSizeGB = 2.5
        try await settings.saveSourceFilterOptions(filters)

        func read() async throws -> PlayerSettingsPolicy.ConfirmedReadback {
            try await PlayerSettingsPolicy.loadConfirmedSettings(from: settings,
                runtimeDiagnosticsFallback: false, navigationFallback: .bottomTabBar)
        }
        try await database.writeInTransaction { db in
            try db.execute(sql: "CREATE TABLE playback_readback_writes (key TEXT)")
            try db.execute(sql: """
                CREATE TRIGGER record_playback_readback_write AFTER INSERT ON app_settings
                BEGIN INSERT INTO playback_readback_writes (key) VALUES (new.key); END
                """)
            try db.execute(sql: "ALTER TABLE app_settings RENAME TO unavailable_app_settings")
        }
        await #expect(throws: (any Error).self) { try await read() }
        try await database.writeInTransaction { db in
            try db.execute(sql: "ALTER TABLE unavailable_app_settings RENAME TO app_settings")
        }
        let recovered = try await read()
        #expect(recovered.settings.preferredQuality == .uhd4k)
        #expect(!recovered.settings.autoPlay)
        #expect(recovered.settings.runtimeDiagnosticsEnabled && recovered.settings.guestModeEnabled)
        #expect(recovered.settings.sourceFilterOptions == filters)
        #expect(recovered.externalPlayer == .infuse)
        let writes = try await database.readSnapshot { db in
            try String.fetchAll(db, sql: "SELECT key FROM playback_readback_writes")
        }
        #expect(writes.isEmpty)

        try await settings.setBool(key: SettingsKeys.autoPlayNext, value: true)
        let updated = try await read()
        #expect(updated.settings.autoPlay)
        #expect(try await !settings.allowsAutomaticEpisodeAdvance(scope: .standard))
        #expect(try await settings.allowsAutomaticEpisodeAdvance(scope: .downloadsOnly))
        let intentionalWrites = try await database.readSnapshot { db in
            try String.fetchAll(db, sql: "SELECT key FROM playback_readback_writes")
        }
        #expect(intentionalWrites == [SettingsKeys.autoPlayNext])

        var editedFilters = filters
        editedFilters.dataSaverEnabled = false
        try await database.writeInTransaction { db in
            try db.execute(sql: """
                CREATE TRIGGER block_data_saver_write BEFORE INSERT ON app_settings
                WHEN new.key = '\(SettingsKeys.dataSaverEnabled)'
                BEGIN SELECT RAISE(ABORT, 'fixture write failure'); END
                """)
        }
        await #expect(throws: (any Error).self) { try await settings.saveSourceFilterOptions(editedFilters) }
        #expect(await settings.hasFailedSourceFilterSave())
        try await database.writeInTransaction { db in
            try db.execute(sql: "DROP TRIGGER block_data_saver_write")
        }
        await #expect(throws: (any Error).self) { try await read() }
        let beforeExplicitSave = try await database.sourceFilterSettings()
        #expect(SourceFilterOptions.fromStorage(beforeExplicitSave) == filters)
        try await settings.retryFailedSourceFilterSave()
        #expect(await !settings.hasFailedSourceFilterSave())
        let afterExplicitSave = try await read()
        #expect(afterExplicitSave.settings.sourceFilterOptions == editedFilters)
        #expect(try await settings.allowsAutomaticEpisodeAdvance(scope: .standard))
    }

    @Test func usingSavedSourceLimitsClearsOnlyTheShownFailureWithoutWritingPreferences() async throws {
        let db = try DatabaseManager(inMemoryNamed: "source-limits-recovery-\(UUID())")
        try await db.migrate()
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        var saved = SourceFilterPreset.custom.defaultOptions
        saved.dataSaverEnabled = true
        saved.maximumSizeGB = 2.5
        try await settings.saveSourceFilterOptions(saved)
        try await settings.setBool(key: SettingsKeys.autoPlayNext, value: true)
        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.apple.rawValue)
        try await db.writeInTransaction { db in
            try db.execute(sql: """
                CREATE TABLE source_recovery_writes (key TEXT);
                CREATE TRIGGER record_source_recovery_write AFTER INSERT ON app_settings
                BEGIN INSERT INTO source_recovery_writes VALUES (new.key); END;
                CREATE TRIGGER stop_source_limits BEFORE INSERT ON app_settings
                WHEN new.key = '\(SettingsKeys.dataSaverEnabled)'
                BEGIN SELECT RAISE(ABORT, 'controlled source-limit write failure'); END;
                """)
        }

        var rejected = saved
        rejected.dataSaverEnabled = false
        rejected.maximumSizeGB = 25
        await #expect(throws: (any Error).self) { try await settings.saveSourceFilterOptions(rejected) }
        #if !VPSTUDIO_SOURCE_LIMITS_BASELINE
        let stale = try #require(await settings.failedSourceFilterSaveRevision())
        #endif
        rejected.maximumSizeGB = 50
        await #expect(throws: (any Error).self) { try await settings.saveSourceFilterOptions(rejected) }
        await #expect(throws: (any Error).self) { try await SourceFilterOptions.load(settings: settings) }
        await #expect(throws: (any Error).self) { try await settings.allowsAutomaticEpisodeAdvance(scope: .standard) }
        #expect(try await settings.allowsAutomaticEpisodeAdvance(scope: .downloadsOnly))
        let notifications = OSAllocatedUnfairLock(initialState: 0)
        let listener = NotificationCenter.default.addObserver(forName: .sourceFilterOptionsDidChange, object: nil, queue: nil) { note in
            guard (note.object as? SettingsManager) === settings else { return }
            notifications.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(listener) }
        #if !VPSTUDIO_SOURCE_LIMITS_BASELINE
        let current = try #require(await settings.failedSourceFilterSaveRevision())
        #expect(current != stale)
        #expect(await !settings.discardFailedSourceFilterSave(revision: stale))
        try await settings.retryFailedSourceFilterSave(revision: stale)
        #expect(await settings.failedSourceFilterSaveRevision() == current)
        // The trigger is still rejecting writes; selecting saved values
        // must unblock readers without a successful save of any kind.
        #expect(await settings.discardFailedSourceFilterSave(revision: current))
        #expect(await !settings.discardFailedSourceFilterSave(revision: current))
        #endif
        #expect(notifications.withLock { $0 } == 1)
        #expect((try? await SourceFilterOptions.load(settings: settings)) == saved)
        #expect((try? await settings.allowsAutomaticEpisodeAdvance(scope: .standard)) == false)
        #expect(try await settings.allowsAutomaticEpisodeAdvance(scope: .downloadsOnly))
        #expect(await !settings.hasFailedSourceFilterSave())
        #expect(try await settings.getString(key: SettingsKeys.playerPlaybackMode) == PlayerPlaybackMode.apple.rawValue)
        let writes = try await db.readSnapshot { try String.fetchAll($0, sql: "SELECT key FROM source_recovery_writes") }
        #expect(writes.isEmpty)
    }

    #if os(visionOS)
    @MainActor
    @Test
    func playbackReadFailureAndDataSaverNoteRenderAtTwoTextSizes() throws {
        for (name, width, size) in [("standard", CGFloat(560), DynamicTypeSize.large),
                                    ("largest", CGFloat(380), .accessibility5)] {
            var retries = 0
            @discardableResult
            func capture(_ content: some View, as state: String) throws -> Int {
                let render = ImageRenderer(content: content.padding(20).frame(width: width)
                    .background(VPColor.abyss).environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size))
                render.scale = 2
                let image = try #require(render.cgImage)
                #expect(image.width == Int(width * render.scale))
                #expect(image.height > Int(90 * render.scale))
                if let output = ProcessInfo.processInfo.environment["VPSTUDIO_PLAYBACK_SETTINGS_OUTPUT"] {
                    let folder = URL(fileURLWithPath: output, isDirectory: true)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let imageData = try #require(UIImage(cgImage: image).pngData())
                    try imageData.write(to: folder.appending(path: "\(state)-\(name).png"))
                }
                return image.height
            }
            let genericHeight = try capture(PlayerSettingsLoadStatus(failed: true, onRetry: { retries += 1 }), as: "retry")
            #if !VPSTUDIO_SOURCE_LIMITS_BASELINE
            let knownFailureHeight = try capture(PlayerSettingsLoadStatus(failed: true, onRetry: { retries += 1 },
                onRetrySourceSave: { retries += 1 }, onUseSavedSourceLimits: { retries += 1 }), as: "source-recovery")
            #expect(knownFailureHeight < genericHeight)
            try capture(PlayerSourceLimitsSaveRecovery(onRetry: { retries += 1 }, onUseSaved: { retries += 1 }),
                        as: "unsaved-limits")
            #endif
            // The default visionOS UISwitch cannot render without a mounted scene.
            try capture(PlayerEpisodeAdvanceSettings(autoPlayNext: .constant(true), dataSaverEnabled: true)
                .toggleStyle(DetachedTogglePreviewStyle()), as: "data-saver")
            #expect(retries == 0)
        }
    }

    private struct DetachedTogglePreviewStyle: ToggleStyle {
        func makeBody(configuration: ToggleStyleConfiguration) -> some View {
            HStack(alignment: .firstTextBaseline) {
                configuration.label.fixedSize(horizontal: false, vertical: true)
                Spacer()
                Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
            }
        }
    }
    #endif

    private func contents(of relativePath: String) throws -> String {
        let absolutePath = repoRootURL().appendingPathComponent(relativePath).path
        return try String(contentsOfFile: absolutePath, encoding: .utf8)
    }

    private func repoRootURL() -> URL {
        var url = TestSourceTree.url(#filePath).deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: url.appendingPathComponent("Package.swift").path) {
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        return url
    }
}
