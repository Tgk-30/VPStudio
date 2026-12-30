#if os(visionOS)
import GRDB
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@MainActor
@Suite(.serialized)
struct CinemaPlaybackStartTests {
    private typealias Destination = PlayerEnvironmentAutoOpenPolicy.Destination

    private func resolve(_ defaults: EnvironmentPlaybackDefaults, saved: EnvironmentAsset? = nil,
                         current: () -> Bool = { true }) async -> Destination? {
        await PlayerEnvironmentAutoOpenPolicy.destinationForAutoOpen(
            readDefaults: { defaults }, canContinue: current,
            selectedAsset: { saved },
            suggestedAsset: { Issue.record("Unexpected genre lookup"); return nil },
            selectSuggestedAsset: { _ in Issue.record("Unexpected catalog write"); return false }
        )
    }

    @Test func cinemaSurvivesReopeningWithoutTakingTheSavedRoomsPlace() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("start.sqlite").path
        let writer = try DatabaseManager(path: path)
        try await writer.migrate()
        let asset = EnvironmentAsset(id: "coast", name: "Coast", sourceType: .imported, assetPath: "/fixture/coast.hdr")
        try await writer.saveEnvironmentAsset(asset)
        #expect(try await writer.saveEnvironmentSelection(assetID: asset.id))
        let saved = try #require(try await writer.fetchActiveEnvironmentAsset())
        let settings = SettingsManager(database: writer, secretStore: TestSecretStore())
        let preference = EnvironmentPlaybackPreference()
        await preference.refresh { try await settings.environmentPlaybackDefaults() }
        let task = try #require(preference.choose(.cinema) { try await settings.saveEnvironmentPlaybackStart($0) })
        #expect(preference.pending == .cinema)
        #expect(await preference.automaticOpenRevision() == preference.revision)
        #expect(await task.value)
        #expect(preference.confirmed?.start == .cinema)

        let reader = try DatabaseManager(path: path)
        let reopened = try await reader.environmentPlaybackDefaults()
        #expect(await resolve(reopened, saved: saved) == .cinema)
        #expect(try await reader.fetchActiveEnvironmentAsset() == saved)
        #expect(try await reader.getSetting(key: SettingsKeys.preferredEnvironment) == saved.id)
        #expect(try await reader.getSetting(key: SettingsKeys.autoSuggestEnvironmentByGenre) == nil)
        for choice in [EnvironmentPlaybackStart.savedRoom, .smartRoom, .movieWindow] {
            _ = try await settings.saveEnvironmentPlaybackStart(.cinema)
            let current = try await settings.saveEnvironmentPlaybackStart(choice)
            let result = await resolve(current, saved: saved)
            #expect(current.start == choice)
            #expect(result == (choice == .movieWindow ? nil : .asset(saved)))
            #expect(try await reader.getSetting(key: SettingsKeys.autoOpenCinema) == nil)
        }
    }

    @Test func clearingAndPruningAnImportAreNotTheSameAsChoosingCinema() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        #expect(try await db.saveEnvironmentSelection(assetID: nil))
        let chosen = try await db.saveEnvironmentPlaybackStart(.cinema)
        #expect(chosen.roomWasCleared)
        #expect(await resolve(chosen) == .cinema)
        let other = EnvironmentAsset(id: "other", name: "Other", sourceType: .imported, assetPath: "/fixture/other.hdr")
        try await db.saveEnvironmentAsset(other)
        #expect(try await db.saveEnvironmentSelection(assetID: other.id))
        #expect(try await db.deleteEnvironmentAsset(id: other.id))
        let pruned = try await db.environmentPlaybackDefaults()
        #expect(await resolve(pruned) == .cinema)
        #expect(try await db.saveEnvironmentSelection(assetID: nil))
        let cleared = try await db.environmentPlaybackDefaults()
        #expect(cleared.start == .movieWindow)
        #expect(await resolve(cleared) == nil)
    }

    @Test func interruptedCinemaWriteCannotEnableAnyAutomaticSpace() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("refuse.sqlite").path
        let db = try DatabaseManager(path: path)
        try await db.migrate()
        let initial = try await db.saveEnvironmentPlaybackStart(.movieWindow)
        let peer = try DatabaseQueue(path: path)
        try await peer.write { connection in
            try connection.execute(sql: """
                CREATE TRIGGER reject_cinema BEFORE INSERT ON app_settings
                WHEN new.key = 'auto_open_cinema'
                BEGIN SELECT RAISE(ABORT, 'controlled write refusal'); END
                """)
        }
        let preference = EnvironmentPlaybackPreference(confirmed: initial)
        let task = try #require(preference.choose(.cinema) { try await db.saveEnvironmentPlaybackStart($0) })
        #expect(await preference.automaticOpenRevision() == nil)
        #expect(await task.value == false)
        #expect(preference.failure == .save(.cinema))
        #expect(preference.confirmed == initial)
        #expect(try await db.environmentPlaybackDefaults() == initial)
        try await peer.write { try $0.execute(sql: "DROP TRIGGER reject_cinema") }
        let retry = try #require(preference.choose(.cinema) { try await db.saveEnvironmentPlaybackStart($0) })
        #expect(await retry.value)
        #expect(try await db.environmentPlaybackDefaults().start == .cinema)
    }

    @Test func lateCinemaReadDoesNotReplaceANewerExplicitChoice() async throws {
        var intent = PlayerEnvironmentAutoOpenIntent()
        intent.queue()
        intent.startupSucceeded()
        let request = intent.consumeReadyRequestID()
        let id = try #require(request)
        let result = await PlayerEnvironmentAutoOpenPolicy.destinationForAutoOpen(readDefaults: {
            intent.supersede()
            return .init(autoOpen: "1", suggestByGenre: "1", cleared: nil, cinema: "1")
        }, canContinue: { intent.isCurrent(id) }, selectedAsset: {
            Issue.record("A superseded request must not look up assets"); return nil
        }, suggestedAsset: { nil }, selectSuggestedAsset: { _ in false })
        #expect(result == nil)
        let disabled = EnvironmentPlaybackDefaults(autoOpen: "0", suggestByGenre: nil, cleared: nil, cinema: "1")
        #expect(await resolve(disabled) == nil)
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func startPreferenceShowsBothCinemaAndWindowFallback(size: DynamicTypeSize) throws {
        let large = size.isAccessibilitySize
        let width: CGFloat = large ? 456 : 1024
        let states: [(String, EnvironmentPlaybackStart?, EnvironmentPlaybackPreference.Failure?)] = [
            ("selected", nil, nil),
            ("pending", EnvironmentPlaybackStart.cinema, nil),
            ("failed", nil, EnvironmentPlaybackPreference.Failure.save(.cinema))
        ]
        for (name, pending, failure) in states {
            let snapshot = EnvironmentPlaybackDefaults(autoOpen: name == "selected" ? "1" : "0",
                suggestByGenre: nil, cleared: "1", cinema: name == "selected" ? "1" : nil)
            let panel = EnvironmentPlaybackStartPanel(confirmed: snapshot, pending: pending,
                failure: failure, isLoading: false, onSelect: { _ in }, onReload: {})
            let renderer = ImageRenderer(content: panel.padding(20).frame(width: width)
                .background(VPColor.abyss)
                .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark))
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            #expect(image.width == Int(width) && image.height > (large ? 600 : 175))
            guard let output = ProcessInfo.processInfo.environment["VPSTUDIO_CINEMA_START_OUT"] else { continue }
            let folder = URL(fileURLWithPath: output, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try #require(UIImage(cgImage: image).pngData())
            try data.write(to: folder.appending(path: "\(name)-\(large ? "largest" : "standard").png"))
        }
    }
}
#endif
