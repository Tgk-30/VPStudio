import Foundation
import SwiftUI
import Synchronization
import GRDB
import Testing
@testable import VPStudio

@Suite("Saved media sources and Files")
struct MediaSourceTests {
    private func store() async throws -> MediaSourceStore {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        return MediaSourceStore(database: database, secrets: TestSecretStore())
    }

    /// An unknown kind is kept for the version that knows it, and doesn't hide the rest.
    @Test func aLocationOfAnUnknownKindDoesNotHideTheOthers() async throws {
        let store = try await store()
        for name in ["c", "b", "A"] {
            try await store.add(MediaSource(id: UUID().uuidString, kind: .webDAV, name: name, address: "https://127.0.0.1",
                                            bookmark: nil, requiresAccount: false))
        }
        try await store.database.writeInTransaction { db in
            try db.execute(sql: "UPDATE media_sources SET kind = 'From another version' WHERE name = 'b'")
        }
        #expect(try await store.all().map(\.name) == ["A", "c"])
        #expect(try await store.database.readSnapshot { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM media_sources") } == 3)
    }

    /// Take the reader back from the playback request, not from the fixture.
    /// The same file may still be open in a preview when its location is forgotten.
    @MainActor
    @Test(.serialized, arguments: [MediaSource.Kind.webDAV, .jellyfin, .emby, .plex, .googleDrive, .dropbox,
                      .oneDrive, .nfs, .upnp, .ftp], [false, true])
    func anOpenMovieStopsAtTheNextRangeAfterForgetOrReset(kind: MediaSource.Kind, reset: Bool) async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let fixture = CloudFixture { _ in throw SourceIssue.invalidResponse }
        let store: MediaSourceStore
        let source: MediaSource
        if kind.isCloud {
            let drive = try await fixture.source(kind)
            store = drive.store
            source = drive.source
        } else {
            store = try await CloudFixture.store()
            let address = switch kind {
            case .nfs: "nfs://127.0.0.1/Movies"
            case .ftp: "ftp://127.0.0.1/Movies"
            default: "http://127.0.0.1:8181/"
            }
            source = MediaSource(id: UUID().uuidString, kind: kind, name: "Shelf",
                                 address: address, bookmark: nil, requiresAccount: false)
            try await store.add(source)
        }
        let app = AppState(database: store.database, secretStore: store.secrets,
                           testHooks: .init(cleanupPersistentArtifacts: { _ in }))
        app.resetDependencies = sandbox.dependencies
        let live = MediaSourceStore(database: store.database, secrets: store.secrets,
                                    gate: app.dataMutationGate, generation: app.dataMutationGeneration)
        let item = SourceItem(id: "Film.mp4", name: "Film.mp4", isFolder: false, size: 64)
        let ranges = Mutex([Range<Int64>]())
        let input = try SourceRangeInput(length: 64, chunkBytes: 16) { range in
            ranges.withLock { $0.append(range) }
            return Data(repeating: 42, count: range.count)
        }
        let playback = try await SourcePlayback.prepare(stream: input.stream(for: item), source: source,
                                                        item: item, store: live)
        let bound = try #require(playback.request.stream.sourceInput)
        let reader = try bound.makeReader()
        defer { reader.cancel() }
        let delivered = try await Task.detached {
            var byte: UInt8 = 0
            let count = try reader.read(into: &byte, count: 1)
            try #require(count == 1)
            return byte
        }.value
        try #require(delivered == 42 && ranges.withLock { $0 } == [0..<16])
        if reset { try await app.resetAllData() }
        else { try await live.forget(source) }
        let empty = try await live.all().isEmpty
        try #require(empty)
        let failure = try await Task.detached { () throws -> NativeSourceFailure? in
            var byte: UInt8 = 0
            // The first block is already here. Only a cache miss needs the server.
            let buffered = try reader.read(into: &byte, count: 1)
            #expect(buffered == 1 && byte == delivered)
            do {
                _ = try reader.seek(to: 32, relativeTo: SEEK_SET)
                _ = try reader.read(into: &byte, count: 1)
                return nil
            } catch let issue as NativeSourceFailure {
                #expect(throws: NativeSourceFailure.sourceRemoved) {
                    _ = try reader.read(into: &byte, count: 1)
                }
                return issue
            }
        }.value
        let issue = try #require(failure)
        #expect(issue == .sourceRemoved)
        #expect(issue.localizedDescription == "This source is no longer saved. Add it again in Sources to play this file.")
        let reason = NativeEngineFallback.classify(issue)
        #expect(reason == .source(.sourceRemoved) && !NativeEngineFallback.allowsHandOver(reason))
        #expect(!reason.isTemporary)
        #expect(PlayerStreamLinkRecovery.refreshPlan(for: playback.request.stream, priorAttempts: 0) == nil)
        #expect(PlayerStreamLinkRecovery.readyLinkIneligibility(for: playback.request.stream, priorAttempts: 0) == .localFile)
        let copy = PlayerViewStatePolicy.playbackFailureCopy(failures: ["Connection timed out"], stream: playback.request.stream)
        #expect(copy.summary == issue.localizedDescription && copy.detail == copy.summary)
        #if os(visionOS)
        if kind == .webDAV && !reset {
            let request = playback.request
            app.activePlayerSession = request
            let defaults = sandbox.dependencies.defaults
            let player = PlayerView(stream: request.stream, availableStreams: [request.stream],
                mediaTitle: request.mediaTitle, mediaId: request.mediaId, sessionID: request.id, sessionRequest: request,
                initialPlaybackState: .failed, initialPlaybackMessage: copy.summary, initialPlaybackError: copy.detail,
                disablesAutomaticTasks: true)
                .environment(app).environment(VPPlayerEngine())
                .environment(CinemaSettings(loadPersisted: false, defaults: defaults))
                .defaultAppStorage(defaults).environment(\.artworkDemandSuspended, true)
                .frame(width: 1100, height: 680)
            let host = SwiftUIViewDiagnosticHost.LiveHost(player, width: 1100, height: 680)
            defer { host.close() }
            try #require(await SwiftUIViewDiagnosticHost.waitUntil {
                host.accessibleText().contains { $0.contains(copy.summary) }
            })
            for label in ["Try Again", "Retry Opening", "Play from Beginning", "Sign in to the server again"] {
                #expect(!host.accessibleText().contains { $0.localizedCaseInsensitiveContains(label) })
            }
        }
        #endif
        // A preview can request a new cursor even after the main reader stops.
        let rejected = await Task.detached {
            do {
                let preview = try bound.makeReader()
                defer { preview.cancel() }
                var byte: UInt8 = 0
                _ = try preview.read(into: &byte, count: 1)
                return false
            } catch let issue as NativeSourceFailure { return issue == .sourceRemoved }
            catch { return false }
        }.value
        #expect(rejected)
        #expect(ranges.withLock { $0 } == [0..<16])
    }

    @Test
    func forgettingAFolderLetsOnlyTheOpenFileFinish() async throws {
        let store = try await store()
        let files = SystemFileSource(store: store)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Local.mp4")
        try Data([1, 2, 3, 4]).write(to: file)
        let source = try await files.save(root)
        let listing = try await files.contents(source, path: "")
        let item = try #require(listing.first)
        let playback = try await files.open(source, item: item)
        let access = try #require(playback.access)
        let handle = try FileHandle(forReadingFrom: playback.request.stream.streamURL)
        defer { try? handle.close() }
        let first = try handle.read(upToCount: 2)
        try #require(first == Data([1, 2]))
        try await store.forget(source)
        let last = try withExtendedLifetime(access) { try handle.readToEnd() }
        #expect(last == Data([3, 4]))
        await #expect(throws: SourceIssue.sourceRemoved) { _ = try await files.open(source, item: item) }
    }

    @Test func staleBrowseCannotRestoreABookmarkAfterReset() async throws {
        let store = try await store()
        await store.gate.beginReset(nextGeneration: 1)
        await store.gate.finishReset()
        let source = MediaSource(id: UUID().uuidString, kind: .folder, name: "One", address: nil,
                                 bookmark: Data([1]), requiresAccount: false)
        await #expect(throws: DataMutationGateError.staleGeneration) { try await store.add(source) }
        let saved = try await store.all()
        #expect(saved.isEmpty)
    }

    @Test func migrationAndForgetKeepAccountOutOfSQLite() async throws {
        let store = try await store()
        try await store.database.writeInTransaction { db in
            try db.drop(table: "source_places")
            try db.drop(table: "media_sources")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier IN ('v32_media_sources', 'v33_source_places')")
        }
        try await store.database.saveMediaItem(.init(id: "kept", type: .movie, title: "Kept"))
        try await store.database.migrate()
        let source = MediaSource(id: UUID().uuidString, kind: .webDAV, name: "Home",
                                 address: "https://127.0.0.1/library", bookmark: nil, requiresAccount: true)
        let account = SourceAccount(username: UUID().uuidString, password: UUID().uuidString)
        try await store.add(source, account: account)
        let saved = try await store.all()
        #expect(saved == [source])
        let isolated = try await store.database.readSnapshot { db in
            let row = try Row.fetchOne(db, sql: "SELECT * FROM media_sources")
            let text = row?.description ?? ""
            let kept = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM media_cache")
            return !text.contains(account.username) && !text.contains(account.password) && kept == 1
        }
        #expect(isolated)
        let recovered = try await store.account(for: source)
        let matches = recovered?.username == account.username && recovered?.password == account.password
        #expect(matches)
        try await store.forget(source)
        let empty = try await store.all().isEmpty
        let removed = try await store.secrets.getSecret(for: source.secretKey) == nil
        #expect(empty && removed)
    }

    @Test func bookmarkedFolderReopensAndHandsOffTheSameFileAndResume() async throws {
        let store = try await store()
        let files = SystemFileSource(store: store)
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("Series", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let file = folder.appendingPathComponent("Feature.mkv")
        try Data([1, 2, 3]).write(to: file)
        try manager.createSymbolicLink(at: folder.appendingPathComponent("alias.mkv"), withDestinationURL: file)
        let source = try await files.save(root)
        let single = try await files.save(file)
        let saved = try await store.all()
        let restored = try #require(saved.first { $0.id == source.id })
        #expect(restored.bookmark != nil && restored.address == nil)
        let reopened = SystemFileSource(store: store)
        let folders = try await reopened.contents(restored, path: "")
        #expect(folders.map(\.id) == ["Series"])
        let items = try await reopened.contents(restored, path: "Series")
        #expect(items.map(\.id) == ["Series/Feature.mkv"])
        let item = try #require(items.first)
        let mediaID = restored.mediaID(for: item.id)
        #expect(mediaID != single.mediaID(for: ""))
        #expect(mediaID != restored.mediaID(for: "Other/Feature.mkv"))
        try await store.database.saveWatchHistory(.init(id: "resume", mediaId: mediaID, title: "Feature",
                                                         progress: 30, duration: 120, watchedAt: .now, isCompleted: false))
        let playback = try await reopened.open(restored, item: item)
        let request = playback.request
        #expect(request.playbackScope == .downloadsOnly && request.playbackScope.admits(request.stream))
        #expect(request.mediaId == mediaID && request.stream.fileName == item.name)
        #expect(request.downloadedStart(for: request.stream, episodeID: nil) == .offerResume(time: 30, duration: 120))
        let standalone = try await reopened.contents(single, path: "")
        let rootItem = try #require(standalone.first)
        let own = try await reopened.open(single, item: rootItem)
        #expect(own.request.initialDownloadedStart == .beginning)
        await #expect(throws: SourceIssue.permission) { try await reopened.contents(restored, path: "../Series") }
        try manager.removeItem(at: file)
        await #expect(throws: (any Error).self) { try await reopened.open(restored, item: item) }
    }

    @Test(arguments: [false, true])
    func bookmarkReopenRequiresCurrentSavedAccess(reset: Bool) async throws {
        let store = try await store()
        let files = SystemFileSource(store: store)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        try Data([1, 2, 3]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let source = try await files.save(file)
        var stale = source
        stale.bookmark = nil
        let rows = try await files.contents(stale, path: "")
        let item = try #require(rows.first)
        let active = try await files.open(stale, item: item)
        if reset {
            await store.gate.beginReset(nextGeneration: 1)
            await store.gate.finishReset()
        } else {
            try await store.forget(source)
        }
        await #expect(throws: SourceIssue.sourceRemoved) { _ = try await files.contents(source, path: "") }
        await #expect(throws: SourceIssue.sourceRemoved) { _ = try await files.open(source, item: item) }
        let bytes = try Data(contentsOf: active.request.stream.streamURL)
        #expect(bytes == Data([1, 2, 3]) && active.access != nil)
    }

    @Test func discsUseOnlyThePickedRootAndKeepTheOriginalHistoryIdentity() async throws {
        let store = try await store()
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("BDMV", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        for name in ["Film.ISO", "Part.sSiF", "InDeX.BDMV", "Other.bdmv", "Trailer.m2ts"] {
            try Data([1]).write(to: folder.appendingPathComponent(name))
        }
        let files = SystemFileSource(store: store) { original, grant in
            let pickedFile = grant.lastPathComponent == original.fileName
            let pickedFolder = grant.lastPathComponent == root.lastPathComponent
            guard original.streamURL.isFileURL, pickedFolder || pickedFile,
                  original.fileName != "Trailer.m2ts", original.fileName != "Other.bdmv",
                  original.fileName != "InDeX.BDMV" || pickedFolder else { throw SourceIssue.permission }
            let input = try SourceRangeInput(length: 1) { _ in Data([1]) }
            return try input.stream(for: SourceItem(id: "", name: "Title.m2ts", isFolder: false))
        }
        let index = folder.appendingPathComponent("InDeX.BDMV")
        await #expect(throws: SourceIssue.discFolder) { try await files.save(index) }
        let saved = try await files.save(root)
        let rows = try await files.contents(saved, path: "BDMV")
        let listing = SourceListing(rows, order: .name, videosOnly: true)
        #expect(Set(listing.items.map(\.name)) == ["Film.ISO", "Part.sSiF", "InDeX.BDMV", "Trailer.m2ts"])
        for item in listing.items {
            let playback = try await files.open(saved, item: item)
            let request = playback.request
            #expect(request.mediaId == saved.mediaID(for: item.id) && request.mediaTitle == item.name)
            #expect(request.playbackScope.admits(request.stream))
            #expect(playback.access?.root.lastPathComponent == root.lastPathComponent)
            if item.name == "Trailer.m2ts" {
                #expect(request.stream.streamURL.isFileURL && request.stream.sourceInput == nil)
            } else {
                #expect(request.stream.fileName == "Title.m2ts" && request.stream.sourceInput != nil)
                let remote = SourceItem(id: item.id, name: item.name, isFolder: false)
                #expect(!remote.playable)
            }
        }
        for leaf in ["Film.ISO", "Part.sSiF"] {
            let single = try await files.save(folder.appendingPathComponent(leaf))
            let items = try await files.contents(single, path: "")
            let item = try #require(items.first)
            let playback = try await files.open(single, item: item)
            #expect(playback.request.stream.sourceInput != nil)
            #expect(playback.access?.root.lastPathComponent == leaf)
        }
    }

    @Test func discErrorsAreNotReplacedWithAGenericStorageFailure() async throws {
        let store = try await store()
        let manager = FileManager.default
        let url = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".iso")
        try Data([1]).write(to: url)
        defer { try? manager.removeItem(at: url) }
        let files = SystemFileSource(store: store)
        let source = try await files.save(url)
        let items = try await files.contents(source, path: "")
        let item = try #require(items.first)
        for failure in [NativeDiscSource.Failure.encrypted, .unrecognized] {
            let refusing = SystemFileSource(store: store) { _, _ in throw failure }
            await #expect(throws: failure) { try await refusing.open(source, item: item) }
            #expect(SourceIssue.from(failure).errorDescription == failure.errorDescription)
        }
        let cancelled = SystemFileSource(store: store) { _, _ in throw CancellationError() }
        await #expect(throws: CancellationError.self) { try await cancelled.open(source, item: item) }
        let denied = SystemFileSource(store: store) { _, _ in throw CocoaError(.fileReadNoPermission) }
        await #expect(throws: CocoaError.self) { try await denied.open(source, item: item) }
    }

    @Test func watchedMarksAreScopedToTheShareAndVisibleRowsAndHiddenInGuestMode() async throws {
        let store = try await store()
        let browser = SourceBrowser(store: store)
        let first = MediaSource(id: UUID().uuidString, kind: .folder, name: "First", address: nil,
                                bookmark: Data([1]), requiresAccount: false)
        let second = MediaSource(id: UUID().uuidString, kind: .folder, name: "Second", address: nil,
                                 bookmark: Data([2]), requiresAccount: false)
        let entries = [SourceItem(id: "A", name: "A.mp4", isFolder: false, watched: true),
                       SourceItem(id: "B", name: "B.mp4", isFolder: false)]
        let listing = SourceListing(entries, order: .name, videosOnly: true)
        try await store.database.saveWatchHistory(.init(id: UUID().uuidString, mediaId: first.mediaID(for: "B"),
            title: "B.mp4", progress: 120, duration: 120, watchedAt: .now, isCompleted: true))
        let partial = try await browser.watched(first, listing: listing, visible: 1)
        let local = try await browser.watched(first, listing: listing, visible: 2)
        let other = try await browser.watched(second, listing: listing, visible: 2)
        #expect(partial == ["A"] && local == ["A", "B"] && other == ["A"])
        _ = try await store.database.setGuestModeAndUpdateSearchHistoryAuthority("true")
        let guest = try await browser.watched(first, listing: listing, visible: 2)
        #expect(guest.isEmpty)
    }

    @Test func pagedFilteringIsStableWithFoldersAndMixedExtensions() {
        var rows = (1...201).map { SourceItem(id: String($0), name: "Part \($0).MKV", isFolder: false, size: Int64($0)) }
        rows += [.init(id: "a", name: "Z", isFolder: true), .init(id: "b", name: "Art.png", isFolder: false),
                 .init(id: "c", name: "Links.m3u8", isFolder: false), .init(id: "d", name: "Empty.mp4", isFolder: false, size: 0)]
        let filtered = SourceListing(rows, order: .name, videosOnly: true)
        let pages = [0, 80, 160].flatMap { filtered.page(at: $0) }
        #expect(pages.count == 202 && Set(pages.map(\.id)).count == 202)
        #expect(pages.prefix(4).map(\.id) == ["a", "1", "2", "3"])
        let all = SourceListing(rows, order: .size, videosOnly: false)
        #expect(all.items.count == 205 && all.items[1].id == "201")
    }
}
