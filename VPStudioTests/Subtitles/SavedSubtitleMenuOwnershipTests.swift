import Foundation
import GRDB
import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite("Saved subtitle menu ownership")
struct SavedSubtitleMenuOwnershipTests {
    private func playerSource() throws -> String {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let file = ProcessInfo.processInfo.environment["VPSTUDIO_SAVED_SUBTITLE_PLAYER_SOURCE"]
            .map { URL(fileURLWithPath: $0) }
            ?? root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift")
        return try String(contentsOf: file, encoding: .utf8)
    }

    private func section(_ source: String, from start: String, to end: String) throws -> Substring {
        let begin = try #require(source.range(of: start))
        let finish = try #require(source.range(of: end, range: begin.upperBound..<source.endIndex))
        return source[begin.lowerBound..<finish.lowerBound]
    }

    @Test func closingTheMenuRetiresFileWorkAndSavedSubtitleReadsBeforeItCanReopen() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
                                encoding: .utf8)
        let start = try #require(source.range(of: "private func closeSubtitlePicker()"))
        let end = try #require(source.range(of: "private var subtitlePickerSheet", range: start.upperBound..<source.endIndex))
        let close = source[start.lowerBound..<end.lowerBound]
        let retire = try #require(close.range(of: "retireSubtitleFileImport()"))
        let shelf = try #require(close.range(of: "savedDownloadSubtitleShelf.retire()"))
        let hide = try #require(close.range(of: "isShowingSubtitlePicker = false"))
        #expect(retire.lowerBound < hide.lowerBound && shelf.lowerBound < hide.lowerBound)
        #expect(close.contains("savedDownloadSubtitleRefresh = UUID()"))

        let host = try #require(source.range(of: "private var subtitleFilePickerHost"))
        let begin = try #require(source.range(of: "private func beginSubtitleFileImport", range: host.upperBound..<source.endIndex))
        let importer = source[host.lowerBound..<begin.lowerBound]
        #expect(importer.contains("if let request = subtitleFilePickerRequest"))
        #expect(importer.contains("guard subtitleFilePickerRequest == request else { return }"))
        #expect(importer.contains("handleSubtitleFileChoice(result, for: request)"))
        #expect(importer.contains("guard subtitleFilePickerRequest == request, subtitleFileImportTask == nil else { return }"))
        #expect(importer.contains(".id(request.id)"))
    }

    @Test func failedStorageReadIsNotAnEmptyShelfAndRetryFindsTheSameSavedSubtitle() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("menu.sqlite").path
        let database = try DatabaseManager(path: path)
        try await database.migrate()
        let scope = try await downloadScope(root: root, database: database)
        let sidecar = root.appendingPathComponent("Chapter.en.srt")
        try "1\n00:00:04,250 --> 00:00:06,750\nSaved dialogue\n".write(to: sidecar, atomically: true, encoding: .utf8)
        let prepared = try PreparedExternalSubtitle.loadLocalFile(sidecar, keepBody: true)
        try await database.saveDownloadSubtitle(prepared, in: scope, replacing: nil)
        let entry = SavedDownloadSubtitle(subtitle: prepared.subtitle)
        let bytes = try Data(contentsOf: sidecar)

        let sql = try DatabaseQueue(path: path)
        try await sql.write { db in
            try db.execute(sql: "ALTER TABLE saved_download_subtitles RENAME TO paused_saved_subtitles")
        }
        let shelf = SavedDownloadSubtitleShelf()
        let source = UUID()
        let failed = SavedDownloadSubtitleLookup(scope: scope, sourceRevision: source, dataGeneration: 1, refresh: UUID())
        let retry = SavedDownloadSubtitleLookup(scope: scope, sourceRevision: source, dataGeneration: 1, refresh: UUID())
        await shelf.refresh(failed, read: { try await database.savedDownloadSubtitle(in: scope) }, ownsLookup: { true })
        #expect(shelf.phase(for: failed) == .unavailable)
        #expect(shelf.phase(for: retry) == .checking)
        try await sql.write { db in
            try db.execute(sql: "ALTER TABLE paused_saved_subtitles RENAME TO saved_download_subtitles")
        }
        await shelf.refresh(retry, read: { try await database.savedDownloadSubtitle(in: scope) }, ownsLookup: { true })
        #expect(shelf.phase(for: retry) == .available(entry))
        #expect(shelf.phase(for: failed) == .checking)
        let file = try await database.readSavedDownloadSubtitle(in: scope, expectedID: entry.subtitle.id)
        #expect(file.body == bytes)
        #expect(try Data(contentsOf: sidecar) == bytes)
    }

    @Test func addAndSaveCarriesTheFileRequestThroughSelectionAndPersistence() throws {
        let source = try playerSource()
        let intake = try section(source, from: "private func handleSubtitleFileChoice(",
                                 to: "private func useSavedDownloadSubtitle(")
        let choose = try #require(intake.range(of: "selectExternalSubtitle(index: track, fromFileImport: request)"))
        let ownSave = try #require(intake.range(of: "let toSave, ownsSubtitleFileImport(request)"))
        let save = try #require(intake.range(of: "database.saveDownloadSubtitle(toSave, in: target.scope, replacing: target.expectedID)"))
        let complete = try #require(intake.range(of: "finishSubtitleFileImport(request)", range: save.upperBound..<intake.endIndex))
        #expect(choose.lowerBound < ownSave.lowerBound && ownSave.lowerBound < save.lowerBound)
        #expect(intake[save.upperBound..<complete.lowerBound].contains("guard !Task.isCancelled, ownsSubtitleFileImport(request)"))
        #expect(intake.contains("Added for this session only."))
    }

    @Test func onlyAnOwnedFileSelectionPreservesItsRequestWhileOtherChoicesStillCancelIt() throws {
        let source = try playerSource()
        let select = try section(source, from: "private func selectExternalSubtitle(",
                                 to: "private func activateLoadedSubtitleTrack(")
        let fileBranch = try #require(select.range(of: "if let request {"))
        let otherBranch = try #require(select.range(of: "\n        } else {", range: fileBranch.upperBound..<select.endIndex))
        let manual = try #require(select.range(of: "activateLoadedSubtitleTrack(index)"))
        let fileWork = select[fileBranch.upperBound..<otherBranch.lowerBound]
        #expect(fileWork.contains("guard !Task.isCancelled, ownsSubtitleFileImport(request) else { return false }"))
        #expect(fileWork.contains("cancelPendingSubtitleDownload()"))
        #expect(fileWork.contains("cancelEmbeddedTextCopy()"))
        #expect(!fileWork.contains("cancelSubtitleDownloadTask()") && !fileWork.contains("retireSubtitleFileImport()"))
        #expect(select[otherBranch.upperBound..<manual.lowerBound].contains("cancelSubtitleDownloadTask()"))
        let off = try section(source, from: "private func selectSubtitlesOff(", to: "private var nativeBitmapSubtitleItem")
        #expect(off.contains("cancelSubtitleDownloadTask()"))
    }

    @Test func usingASavedSubtitleClosesOnlyAfterItsOwnSelectionSucceeds() throws {
        let source = try playerSource()
        let reuse = try section(source, from: "private func useSavedDownloadSubtitle(",
                                 to: "private func forgetSavedDownloadSubtitle(")
        let select = try #require(reuse.range(of: "guard selectExternalSubtitle(index: track, fromFileImport: request) else"))
        let close = try #require(reuse.range(of: "finishSubtitleFileImport(request)"))
        #expect(reuse.contains("if existing == nil { engine.removeLoadedSubtitleTrack(track) }"))
        #expect(select.lowerBound < close.lowerBound)
        let finish = try section(source, from: "private func finishSubtitleFileImport(",
                                 to: "private func cancelSubtitleFileImport(")
        let check = try #require(finish.range(of: "guard subtitleFileImportRequest == request"))
        let complete = try #require(finish.range(of: "subtitleFileImportTask = nil"))
        let dismiss = try #require(finish.range(of: "closeSubtitlePicker()"))
        #expect(check.lowerBound < complete.lowerBound && complete.lowerBound < dismiss.lowerBound)
    }

    @Test func retiredReadCannotPublishWhenTheSameDownloadIsReopened() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let scope = try await downloadScope(root: FileManager.default.temporaryDirectory, database: database)
        let shelf = SavedDownloadSubtitleShelf()
        let lookup = SavedDownloadSubtitleLookup(scope: scope, sourceRevision: UUID(), dataGeneration: 1, refresh: UUID())
        let started = AsyncStream<Void>.makeStream()
        let response = AsyncStream<SavedDownloadSubtitle>.makeStream()
        let stale = SavedDownloadSubtitle(subtitle: .init(id: "previous", language: "en",
            fileName: "Earlier.en.srt", url: "", format: .srt))
        let pending = Task {
            await shelf.refresh(lookup, read: {
                started.continuation.yield(())
                started.continuation.finish()
                var iterator = response.stream.makeAsyncIterator()
                return await iterator.next()
            }, ownsLookup: { true })
        }
        for await _ in started.stream { break }
        #expect(shelf.phase(for: lookup) == .checking)
        shelf.retire()
        await shelf.refresh(lookup, read: { nil }, ownsLookup: { true })
        #expect(shelf.phase(for: lookup) == .available(nil))
        response.continuation.yield(stale)
        response.continuation.finish()
        await pending.value
        #expect(shelf.phase(for: lookup) == .available(nil))
    }

    #if os(visionOS)
    @Test(arguments: [false, true])
    func retryRowRendersAtLargestTextWithoutStartingARead(largest: Bool) throws {
        var attempts = 0
        let width: CGFloat = largest ? 360 : 470
        let row = SavedDownloadSubtitleStatusRow(phase: .unavailable) { attempts += 1 }
            .padding(20).frame(width: width, alignment: .leading)
            .background(VPColor.abyss)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: row)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height > 120 && attempts == 0)
        if let out = ProcessInfo.processInfo.environment["VPSTUDIO_SAVED_SUBTITLE_MENU_RENDER"] {
            let file = largest ? "retry-saved-subtitles-largest.png" : "retry-saved-subtitles-standard.png"
            try #require(image.pngData()).write(to: URL(fileURLWithPath: out).appendingPathComponent(file))
        }
    }
    #endif

    private func downloadScope(root: URL, database: DatabaseManager) async throws -> SavedDownloadSubtitleScope {
        let task = DownloadTask(id: UUID().uuidString, mediaId: "tt1000345", episodeId: "tt1000345:2:4",
            fileName: "Episode copy.mkv", status: .completed, bytesWritten: 20, totalBytes: 20,
            destinationPath: root.appendingPathComponent("Episode copy.mkv").path, mediaType: "series")
        try await database.saveDownloadTask(task)
        let stream = try #require(DownloadPlaybackPolicy.sessionRequest(for: task)?.stream)
        return try #require(SavedDownloadSubtitleScope(stream: stream, episodeID: task.episodeId))
    }
}
