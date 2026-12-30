import SwiftUI
import Testing
@testable import VPStudio

/// Library titles can be moved between folders and removed with VoiceOver's
/// actions rotor, the same choices the context menu offers.
@MainActor
@Suite("Library row VoiceOver actions", .serialized)
struct LibraryRowVoiceOverActionTests {
    private func library() async throws -> (SwiftUIViewDiagnosticHost.LiveHost, DatabaseManager, LibraryFolder) {
        let database = try DatabaseManager(inMemoryNamed: "library-actions-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        try await database.saveMediaItem(MediaItem(id: "tt-library-move", type: .movie, title: "Library Move Fixture", tmdbId: 5_151))
        let target = try await database.createLibraryFolder(name: "Weekend", listType: .watchlist)
        try await database.addToLibraryIfMissing(mediaId: "tt-library-move", listType: .watchlist)
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { LibraryView() }.environment(state), width: 1_100, height: 1_200)
        try? await Task.sleep(for: .milliseconds(1_200))
        return (host, database, target)
    }

    private func entry(_ database: DatabaseManager) async throws -> UserLibraryEntry? {
        try await database.fetchLibraryEntries(listType: .watchlist).first { $0.mediaId == "tt-library-move" }
    }

    @Test func aTitleCanBeMovedToAnotherFolderFromTheRotor() async throws {
        let (host, database, target) = try await library()
        defer { host.close() }
        #expect(host.accessibleText().contains("1 title"), "\(host.accessibleText())")
        #expect(host.perform("Move to Weekend", on: "Library Move Fixture"), "\(host.accessibleText())")
        try? await Task.sleep(for: .milliseconds(700))
        #expect(try await entry(database)?.folderId == target.id)
    }

    @Test func aTitleCanBeRemovedFromTheRotor() async throws {
        let (host, database, _) = try await library()
        defer { host.close() }
        #expect(host.perform("Remove from Watchlist", on: "Library Move Fixture"), "\(host.accessibleText())")
        try? await Task.sleep(for: .milliseconds(700))
        #expect(try await entry(database) == nil)
    }
}
