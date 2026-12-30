import SwiftUI
import UniformTypeIdentifiers

struct LibraryTitleListImportSheet: View {
    let onImportComplete: (LibraryTitleListImportSummary) -> Void
    @Environment(AppState.self) private var appState
    @State private var model = LibraryTitleListImportModel()
    @State private var choosesFile = false
    @State private var showsMetadataSettings = false
    @State private var readingFile = false
    @State private var work: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            LibraryTitleListImportContent(model: model, readingFile: readingFile,
                chooseFile: { choosesFile = true }, match: match, edit: edit, save: save,
                openSettings: { showsMetadataSettings = true })
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        VPDismissButton(model.phase == .finished ? "Done" : "Close").buttonStyle(VPBarButtonStyle(isText: true))
                            .disabled(model.phase == .saving)
                    }
                }
        }
        .interactiveDismissDisabled(model.phase == .saving)
        .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.commaSeparatedText, .plainText]) { result in
            guard !readingFile, model.phase == .editing else { return }
            switch result {
            case .success(let url): read(url)
            case .failure(let error): model.reportFileError(error)
            }
        }
        // On top of the list, which is still here afterwards.
        .sheet(isPresented: $showsMetadataSettings) {
            MetadataSettingsSheet(doneAccessibilityID: "library.match.metadataSettings.done",
                                  onDone: { showsMetadataSettings = false })
        }
        .onDisappear { work?.cancel() }
    }

    private func read(_ url: URL) {
        readingFile = true
        let read = Task.detached(priority: .userInitiated) { try LibraryTitleListImport.loadFile(url) }
        work = Task { @MainActor in
            defer { readingFile = false }
            do {
                let text = try await withTaskCancellationHandler {
                    try await read.value
                } onCancel: { read.cancel() }
                guard !Task.isCancelled else { return }
                model.replaceInput(text, fileName: url.lastPathComponent)
            } catch {
                if !Task.isCancelled { model.reportFileError(error) }
            }
        }
    }

    private func match() {
        guard !readingFile, !model.isBusy, !appState.isResettingAllData else { return }
        work?.cancel()
        let generation = appState.dataMutationGeneration
        work = Task { @MainActor in
            await model.match(generation: generation) {
                let configuration = try await appState.settingsManager.getMetadataProviderConfiguration()
                guard generation == appState.dataMutationGeneration,
                      !appState.isResettingAllData else { throw LibraryTitleListImportError.staleReview }
                guard configuration.hasAnyProvider else { throw LibraryTitleListImportError.noProvider }
                let catalog = appState.createMetadataService(configuration: configuration)
                return { entry in try await catalog.search(query: entry.title, type: entry.type, page: 1).items }
            }
        }
    }

    private func edit() {
        work?.cancel()
        model.editInput()
    }

    private func save() {
        guard model.canSave, !appState.isResettingAllData else { return }
        work = Task { @MainActor in
            await model.save { selections, folder, generation in
                guard generation == appState.dataMutationGeneration,
                      !appState.isResettingAllData else { throw LibraryCSVImportError.staleImport }
                return try await appState.libraryCSVImportService.importMatchedTitles(selections,
                    folderName: folder, expectedGeneration: generation)
            }
            guard !Task.isCancelled, let summary = model.summary else { return }
            if summary.added > 0 {
                NotificationCenter.default.post(name: .libraryDidChange, object: nil)
                onImportComplete(summary)
            }
        }
    }
}

struct LibraryTitleListImportContent: View {
    @Bindable var model: LibraryTitleListImportModel
    let readingFile: Bool
    let chooseFile: () -> Void
    let match: () -> Void
    let edit: () -> Void
    let save: () -> Void
    let openSettings: () -> Void

    var body: some View {
        Form {
            if let error = model.errorMessage {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.needsProvider { Button("Open Metadata Settings", action: openSettings) }
                }
            }
            switch model.phase {
            case .editing: inputSection
            case .matching:
                Section {
                    if model.total > 0 {
                        ProgressView(value: Double(model.checked), total: Double(model.total)) {
                            Text("Checking \(model.checked) of \(model.total) titles")
                        }
                    } else {
                        ProgressView("Reading the list…")
                    }
                    Button("Stop Matching", action: edit)
                } footer: {
                    Text("Nothing is added until you review and save.")
                }
            case .review, .saving: reviewSections
            case .finished: resultSection
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Match a Title List")
    }

    private var inputSection: some View {
        Section {
            Button(action: chooseFile) {
                Label("Choose List File", systemImage: "doc")
            }
            .disabled(readingFile)
            .accessibilityIdentifier("library.match.chooseFile")
            if readingFile {
                ProgressView("Reading file…")
            } else if let name = model.fileName {
                Label(name, systemImage: "doc.text").lineLimit(2)
                    .foregroundStyle(.secondary)
            }
            Text("One title per line. Add a year when you know it.")
                .font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $model.text)
                .frame(minHeight: 152)
                .font(.body)
                .disabled(readingFile)
                .accessibilityLabel("Titles to match")
                .accessibilityHint("Paste titles such as Dune (2021), one per line.")
                .accessibilityIdentifier("library.match.input")
            if !model.text.isEmpty {
                Button("Clear List") { model.replaceInput("", fileName: nil) }
                    .disabled(readingFile)
            }
            Button("Find Matches", action: match)
                .buttonStyle(.borderedProminent)
                .disabled(readingFile || model.text.isEmpty)
                .accessibilityIdentifier("library.match.find")
        } header: {
            Text("Paste Titles or Import a List")
        } footer: {
            Text("Letterboxd, title CSVs and text lists. Up to 500 rows and 512 KB. Matching uses your movie and TV catalog. Use Import CSV for ratings and VPStudio History.")
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var reviewSections: some View {
        Section("Review Titles") {
            Text("\(model.selectedCount) selected of \(model.matches.count)")
                .font(.headline)
            Text("Only selected matches will be added. Saved titles stay in their folders.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.skippedRows > 0 {
                Text("\(model.skippedRows) duplicate or unusable rows skipped.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if model.failedCount > 0 {
                Button(model.failedCount == 1 ? "Retry Failed Lookup" : "Retry \(model.failedCount) Failed Lookups", action: match)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("Folder name (optional)").font(.callout).foregroundStyle(.secondary)
                TextField("Main Watchlist", text: $model.folderName)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Folder name (optional)")
                    .accessibilityHint("Leave blank to add to the main Watchlist.")
            }
            Button("Add \(model.selectedCount) to Watchlist", action: save)
                .buttonStyle(.borderedProminent)
                .disabled(!model.canSave)
                .accessibilityIdentifier("library.match.save")
            if model.phase == .saving {
                ProgressView("Saving Watchlist…")
            } else {
                Button("Edit List", action: edit)
            }
        }
        .disabled(model.phase == .saving)
        Section("Matches") {
            ForEach(model.matches) { row in
                VStack(alignment: .leading, spacing: 6) {
                    Text(row.entry.year.map { "\(row.entry.title) (\($0))" } ?? row.entry.title)
                        .font(.headline).accessibilityAddTraits(.isHeader)
                    if row.lookupFailed {
                        Text("Couldn’t check this title.").foregroundStyle(.orange)
                    } else if row.options.isEmpty {
                        Text("No catalog match.").foregroundStyle(.secondary)
                    } else {
                        Picker("Catalog match", selection: Binding(
                            get: { model.matches.first(where: { $0.id == row.id })?.selectedID },
                            set: { model.select($0, for: row.id) }
                        )) {
                            Text("Skip this title").tag(nil as String?)
                            ForEach(row.options) { title in
                                Text(candidateLabel(title)).tag(Optional(title.id))
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .accessibilityLabel("Catalog match for \(row.entry.title)")
                        .accessibilityIdentifier("library.match.result.\(row.id)")
                        if row.selected == nil {
                            Text("Choose a match to include this title.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .disabled(model.phase == .saving)
    }

    private var resultSection: some View {
        Section("Import Complete") {
            if let summary = model.summary {
                Label("\(summary.added) added to Watchlist", systemImage: "checkmark.circle")
                    .font(.headline)
                if let folder = summary.folderName { Label(folder, systemImage: "folder") }
                if summary.alreadySaved > 0 { Text("\(summary.alreadySaved) already saved.") }
                if model.matches.count > model.selectedCount {
                    Text("\(model.matches.count - model.selectedCount) unmatched or left unselected.")
                        .foregroundStyle(.secondary)
                }
                if model.skippedRows > 0 {
                    Text("\(model.skippedRows) duplicate or unusable rows skipped.")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func candidateLabel(_ title: MediaPreview) -> String {
        let year = title.year.map { " (\($0))" } ?? ""
        return "\(title.title)\(year) · \(title.type == .movie ? "Movie" : "Series")"
    }
}
