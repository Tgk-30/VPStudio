import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

struct LibraryListBackupDocument: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { document in document.data }
    }
}

struct LibraryListBackupReview: Sendable {
    let backup: LibraryListBackup
    let fileName: String
    let generation: UInt64
}

struct LibraryListBackupSheet: View {
    let onRestore: (LibraryListRestoreSummary) -> Void
    @Environment(AppState.self) private var appState
    @State private var chooseFile = false
    @State private var saveFile = false
    @State private var document: LibraryListBackupDocument?
    @State private var review: LibraryListBackupReview?
    @State private var result: LibraryListRestoreSummary?
    @State private var work: Task<Void, Never>?
    @State private var busy: LibraryListBackupForm.Work?
    @State private var message: String?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            LibraryListBackupForm(review: review, result: result, busy: busy, message: message, error: error,
                createBackup: createBackup, chooseFile: { chooseFile = true },
                restore: restore, discardReview: { review = nil; error = nil })
                .navigationTitle("List Backup")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        VPDismissButton("Done").buttonStyle(VPBarButtonStyle(isText: true))
                            .disabled(busy == .restoring)
                    }
                }
        }
        .interactiveDismissDisabled(busy == .restoring)
        .fileImporter(isPresented: $chooseFile, allowedContentTypes: [.json]) { selection in
            switch selection {
            case .success(let url): read(url)
            case .failure: error = LibraryListBackupError.unreadable.localizedDescription
            }
        }
        .fileExporter(isPresented: $saveFile, item: document, contentTypes: [.json],
                      defaultFilename: "VPStudio Lists") { result in
            document = nil
            switch result {
            case .success: message = "Backup saved."
            case .failure: error = "Couldn’t save the backup. Choose a different location and try again."
            }
        } onCancellation: {
            document = nil
        }
        .onDisappear { work?.cancel() }
    }

    private func createBackup() {
        guard busy == nil, !appState.isResettingAllData else { return }
        let service = appState.makeLibraryListBackupService()
        let generation = appState.dataMutationGeneration
        busy = .exporting
        result = nil
        message = nil
        error = nil
        work = Task { @MainActor in
            defer { busy = nil }
            do {
                let data = try await service.export()
                guard !Task.isCancelled, appState.dataMutationGeneration == generation,
                      !appState.isResettingAllData else { return }
                document = .init(data: data)
                saveFile = true
            } catch {
                if !Task.isCancelled {
                    self.error = (error as? LibraryListBackupError)?.localizedDescription
                        ?? "Couldn’t read your lists for backup. Try again."
                }
            }
        }
    }

    private func read(_ url: URL) {
        guard busy == nil, !appState.isResettingAllData else { return }
        let generation = appState.dataMutationGeneration
        busy = .reading
        result = nil
        review = nil
        message = nil
        error = nil
        let loader = Task.detached(priority: .userInitiated) { try LibraryListBackup.read(url) }
        work = Task { @MainActor in
            defer { busy = nil }
            do {
                let backup = try await withTaskCancellationHandler {
                    try await loader.value
                } onCancel: { loader.cancel() }
                guard !Task.isCancelled, appState.dataMutationGeneration == generation,
                      !appState.isResettingAllData else { return }
                review = .init(backup: backup, fileName: url.lastPathComponent, generation: generation)
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func restore() {
        guard busy == nil, let review, !appState.isResettingAllData else { return }
        let service = appState.makeLibraryListBackupService()
        busy = .restoring
        error = nil
        work = Task { @MainActor in
            defer { busy = nil }
            do {
                let summary = try await service.restore(review.backup, reviewedAt: review.generation)
                guard appState.dataMutationGeneration == review.generation, !appState.isResettingAllData else { return }
                result = summary
                self.review = nil
                if summary.changed {
                    NotificationCenter.default.post(name: .libraryDidChange, object: nil)
                    onRestore(summary)
                }
            } catch {
                if !Task.isCancelled {
                    if case LibraryListBackupError.staleReview = error { self.review = nil }
                    self.error = (error as? LibraryListBackupError)?.localizedDescription
                        ?? "Couldn’t merge the backup. Nothing was changed."
                }
            }
        }
    }
}

struct LibraryListBackupForm: View {
    enum Work: String {
        case exporting = "Preparing Backup…"
        case reading = "Reading Backup…"
        case restoring = "Adding Saved Lists…"
    }

    let review: LibraryListBackupReview?
    let result: LibraryListRestoreSummary?
    let busy: Work?
    let message: String?
    let error: String?
    let createBackup: () -> Void
    let chooseFile: () -> Void
    let restore: () -> Void
    let discardReview: () -> Void

    var body: some View {
        Form {
            if let review {
                Section("Review Before Merging") {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(review.fileName, systemImage: "doc.text").font(.headline).lineLimit(2)
                        Text(review.backup.exportedAt, format: .dateTime.month(.abbreviated).day().year())
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    LabeledContent("Watchlist entries", value: review.backup.count(.watchlist).formatted())
                    LabeledContent("Favorites entries", value: review.backup.count(.favorites).formatted())
                    LabeledContent("Folders", value: review.backup.folders.count.formatted())
                    Text("Existing lists stay in place. Only missing folders and entries will be added.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Merge into Library", action: restore)
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("library.backup.merge")
                    Button("Cancel Review", action: discardReview)
                }
                .disabled(busy != nil)
            }
            if let busy { Section { ProgressView(busy.rawValue) } }
            if let error {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let message {
                Section { Label(message, systemImage: "checkmark.circle") }
            }
            if let result {
                Section("Restore Complete") {
                    if result.changed {
                        LabeledContent("Entries added", value: result.addedEntries.formatted())
                        LabeledContent("Folders added", value: result.createdFolders.formatted())
                    } else {
                        Label("No changes were needed.", systemImage: "checkmark.circle")
                    }
                    if result.existingEntries > 0 {
                        LabeledContent("Entries already saved", value: result.existingEntries.formatted())
                    }
                }
            }
            if review == nil {
                Section("Back Up Watchlist and Favorites") {
                    Text("Save a copy of both lists, including nested and empty folders. This file does not include watch history, ratings, downloads, or account settings.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button(action: createBackup) {
                        Label("Save Backup File", systemImage: "square.and.arrow.up")
                    }
                    .disabled(busy != nil)
                    .accessibilityIdentifier("library.backup.save")
                }
                Section("Restore into This Library") {
                    Text("Restore adds missing folders and entries. It doesn’t move or remove anything already saved here.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button(action: chooseFile) {
                        Label("Choose Backup File", systemImage: "doc")
                    }
                    .disabled(busy != nil)
                    .accessibilityIdentifier("library.backup.choose")
                }
            }
        }
        .formStyle(.grouped)
    }
}
