import Foundation
import Observation

@MainActor @Observable
final class LibraryTitleListImportModel {
    enum Phase: Equatable { case editing, matching, review, saving, finished }

    var text = ""
    var folderName = ""
    private(set) var fileName: String?
    private(set) var phase = Phase.editing
    private(set) var matches: [LibraryTitleListMatch] = []
    private(set) var checked = 0
    private(set) var total = 0
    private(set) var skippedRows = 0
    private(set) var summary: LibraryTitleListImportSummary?
    private(set) var errorMessage: String?
    private(set) var needsProvider = false
    @ObservationIgnored private var revision = UUID()
    @ObservationIgnored private var reviewGeneration: UInt64?

    var selectedCount: Int { matches.lazy.filter { $0.selected != nil }.count }
    var failedCount: Int { matches.lazy.filter(\.lookupFailed).count }
    var isBusy: Bool { phase == .matching || phase == .saving }

    func replaceInput(_ text: String, fileName: String?) {
        guard phase == .editing else { return }
        self.text = text
        self.fileName = fileName
        folderName = ""
        errorMessage = nil
        needsProvider = false
    }

    func editInput() {
        guard phase != .saving else { return }
        revision = UUID()
        phase = .editing
        matches = []
        checked = 0
        total = 0
        skippedRows = 0
        reviewGeneration = nil
        errorMessage = nil
        needsProvider = false
    }

    func reportFileError(_ error: Error) {
        guard phase == .editing else { return }
        if case LibraryCSVImportError.fileTooLarge = error {
            errorMessage = LibraryTitleListImportError.inputTooLarge.localizedDescription
        } else {
            errorMessage = "Couldn’t read that list. Choose a CSV or text file."
        }
    }

    func match(generation: UInt64,
               connect: () async throws -> LibraryTitleListImport.Lookup) async {
        guard phase == .editing || phase == .review else { return }
        let id = UUID()
        revision = id
        let input = text, name = fileName
        let previousRows = Dictionary(uniqueKeysWithValues: matches.map { ($0.id, $0) })
        let priorPhase = phase
        let retriesFailedLookups = priorPhase == .review && reviewGeneration == generation && failedCount > 0
        let parsed = Task.detached(priority: .userInitiated) { try LibraryTitleListImport.parse(input, fileName: name) }
        phase = .matching
        checked = 0
        total = 0
        errorMessage = nil
        needsProvider = false
        do {
            let draft = try await withTaskCancellationHandler {
                try await parsed.value
            } onCancel: { parsed.cancel() }
            guard revision == id else { return }
            try Task.checkCancellation()
            let requestedEntries = retriesFailedLookups
                ? draft.entries.filter { previousRows[$0.id]?.lookupFailed == true }
                : draft.entries
            total = requestedEntries.count
            let lookup = try await connect()
            guard revision == id else { return }
            try Task.checkCancellation()
            var matches = try await LibraryTitleListImport.match(requestedEntries, lookup: lookup) { count in
                if self.revision == id { self.checked = count }
            }
            guard revision == id else { return }
            try Task.checkCancellation()
            // Retrying failed lookups must not undo reviewed choices or skips.
            if retriesFailedLookups {
                matches += previousRows.values.filter { !$0.lookupFailed }
                matches.sort { $0.id < $1.id }
            }
            self.matches = matches
            skippedRows = draft.skippedRows
            if priorPhase == .editing, folderName.isEmpty { folderName = draft.suggestedFolderName ?? "" }
            reviewGeneration = generation
            phase = .review
        } catch {
            guard revision == id else { return }
            phase = priorPhase
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            if case LibraryTitleListImportError.noProvider = error { needsProvider = true }
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? "Couldn’t open the metadata connection. Try again."
        }
    }

    func select(_ candidateID: String?, for entryID: Int) {
        guard phase == .review, let index = matches.firstIndex(where: { $0.id == entryID }),
              candidateID == nil || matches[index].options.contains(where: { $0.id == candidateID }) else { return }
        matches[index].selectedID = candidateID
    }

    func save(using commit: ([MediaPreview], String?, UInt64) async throws -> LibraryTitleListImportSummary) async {
        guard phase == .review, let generation = reviewGeneration, !Task.isCancelled else { return }
        let selections = matches.compactMap(\.selected)
        guard !selections.isEmpty else { return }
        let folder = LibraryTitleListImport.sanitizedFolderName(folderName)
        phase = .saving
        errorMessage = nil
        do {
            summary = try await commit(selections, folder, generation)
            phase = .finished
        } catch {
            phase = .review
            if case LibraryCSVImportError.staleImport = error {
                errorMessage = LibraryTitleListImportError.staleReview.localizedDescription
                reviewGeneration = nil
            } else if !Task.isCancelled {
                errorMessage = "Couldn’t save the watchlist. Nothing was added. Try again."
            }
        }
    }

    var canSave: Bool { phase == .review && reviewGeneration != nil && selectedCount > 0 }
}
