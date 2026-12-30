import SwiftUI
import UniformTypeIdentifiers

// MARK: - IMDb Import Settings

struct IMDbImportSettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var isShowingImportSheet = false

    var body: some View {
        VPPageShell(
            title: "IMDb Import",
            subtitle: "Bring your IMDb watchlist, ratings, and history in via CSV.",
            suppressesBackgroundMaterial: true
        ) {
            VPCard {
                VStack(alignment: .leading, spacing: VPSpace.snug) {
                    Label("IMDb Export Support", systemImage: "film.stack")
                        .font(VPFont.rowTitle)
                        .foregroundStyle(VPColor.textPrimary)

                    Text("VPStudio supports importing your IMDb data via CSV exports from IMDb. This lets you bring your watchlist, ratings, and watch history into VPStudio without a direct sync API.")
                        .font(VPFont.caption)
                        .foregroundStyle(VPColor.textSecondary)
                }
            }

            VPSettingsSection(title: "Supported Exports", systemImage: "list.bullet.rectangle") {
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    LabeledContent("IMDb Watchlist", value: "Your CSV export from imdb.com/watchlist")
                    LabeledContent("IMDb Ratings", value: "Your ratings CSV export from imdb.com/user")
                    LabeledContent("Watch History", value: "Your watched items CSV")
                }
                .font(VPFont.caption)
                .foregroundStyle(VPColor.textSecondary)
            }

            VPSettingsSection(title: "How to Export from IMDb", systemImage: "square.and.arrow.up") {
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    Text("1. Go to imdb.com and sign in")
                    Text("2. Navigate to your **Watchlist** or **Ratings** page")
                    Text("3. Click **Export** to download a CSV file")
                    Text("4. Use the button below to import it into VPStudio")
                }
                .font(VPFont.caption)
                .foregroundStyle(VPColor.textSecondary)
            }

            VPCard {
                Button {
                    isShowingImportSheet = true
                } label: {
                    Label("Import from CSV", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(VPButtonStyle(kind: .primary))
            }

            VPCard {
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    Text("About IMDb Sync")
                        .font(VPFont.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(VPColor.textPrimary)
                    Text("IMDb does not offer a public sync API. VPStudio handles IMDb data through CSV imports, which is the only officially supported method. Ratings and watchlist items are imported into your VPStudio library and AI taste profile.")
                        .font(VPFont.micro)
                        .foregroundStyle(VPColor.textSecondary)
                }
            }
        }
        .navigationTitle("")
        .sheet(isPresented: $isShowingImportSheet) {
            IMDbCSVImportSheet()
        }
    }
}

enum IMDbCSVImportPolicy {
    static let knownFieldAliases: [Set<String>: String] = [
        ["title", "name", "primarytitle", "originaltitle", "movie", "show"]: "title",
        ["year", "releaseyear", "startyear"]: "year",
        ["type", "titletype", "mediatype", "kind"]: "mediaType",
        ["const", "tconst", "imdbid", "imdbconst", "titleconst", "id"]: "imdbID",
        ["yourrating", "userrating", "rating", "myscore", "myrating", "score", "yourscore", "yourated"]: "userRating",
        ["imdbrating", "imdbscore"]: "imdbRating",
        ["liked", "favorite", "favourite", "isliked"]: "liked",
        ["created", "daterated", "dateadded", "watcheddate", "watchedat", "added", "date"]: "date",
        ["url", "imdburl", "link"]: "url",
    ]

    static func importButtonTitle(hasSelectedFile: Bool, previewDetected: Bool, importInFlight: Bool) -> String {
        guard hasSelectedFile else {
            return previewDetected ? "Change CSV File" : "Preview CSV Before Importing"
        }
        return importInFlight ? "Importing..." : "Import Selected CSV"
    }

    static func targetFolderName(importToFolder: Bool, folderName: String) -> String? {
        guard importToFolder else { return nil }
        let trimmed = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func normalizedHeaders(from headers: [String]) -> [String] {
        headers.map { header in
            header.lowercased().filter { $0.isLetter || $0.isNumber }
        }
    }

    static func normalizedFieldName(_ field: String) -> String? {
        let normalizedField = normalizedHeaders(from: [field]).first ?? ""
        for (aliases, canonicalField) in knownFieldAliases where aliases.contains(normalizedField) {
            return canonicalField
        }
        return nil
    }

    static func normalizedAISuggestedMappings(_ parsed: [String: String?]) -> [String: String] {
        var suggestions: [String: String] = [:]
        for (header, field) in parsed {
            guard let field,
                  let normalizedField = normalizedFieldName(field) else { continue }
            suggestions[header] = normalizedField
        }
        return suggestions
    }

    static func previewRows(from lines: ArraySlice<String>, limit: Int = 3) -> [[String]] {
        var rows: [[String]] = []
        for line in lines {
            guard rows.count < limit else { break }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            rows.append(IMDbCSVImportSheet.parseCSVLine(trimmed))
        }
        return rows
    }
}

// MARK: - IMDb-aware CSV Import Sheet

struct IMDbCSVImportSheet: View {
    @Environment(AppState.self) private var appState

    @State private var csvImportDestination: LibraryCSVImportDestination = .auto
    @State private var csvImportRatings = true
    @State private var csvPromoteLikedToFavorites = true
    @State private var importToFolder = true
    @State private var folderName = ""
    @State private var csvImportInFlight = false
    @State private var csvImportError: String?
    @State private var importSummary: LibraryCSVImportSummary?
    @State private var isShowingPreview = false
    @State private var selectedFileURL: URL?
    @State private var previewDetected = false
    @State private var activeImportTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section("Import Destination") {
                    VPPicker("Import to", selection: $csvImportDestination) {
                        ForEach(LibraryCSVImportDestination.allCases, id: \.self) { dest in
                            Text(dest.displayName).tag(dest)
                        }
                    }
                    Text("When set to **Auto**, VPStudio infers the destination from the filename.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Options") {
                    Toggle("Import ratings into AI profile", isOn: $csvImportRatings)
                    Toggle("Promote liked ratings to Favorites", isOn: $csvPromoteLikedToFavorites)
                        .disabled(!csvImportRatings || csvImportDestination != .auto)

                    Toggle("Import into named folder", isOn: $importToFolder)

                    if importToFolder {
                        VPSettingsField("Folder name (optional)") { TextField("", text: $folderName).vpSettingsFieldSurface() }
                        Text("If blank, VPStudio uses the CSV filename.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button {
                        if selectedFileURL == nil {
                            isShowingPreview = true
                        } else {
                            activeImportTask?.cancel()
                            activeImportTask = Task { await importSelectedOrPickedCSV() }
                        }
                    } label: {
                        Label(
                            IMDbCSVImportPolicy.importButtonTitle(
                                hasSelectedFile: selectedFileURL != nil,
                                previewDetected: previewDetected,
                                importInFlight: csvImportInFlight
                            ),
                            systemImage: "square.and.arrow.down"
                        )
                    }
                    .disabled(csvImportInFlight)
                }

                if selectedFileURL != nil || previewDetected {
                    Section {
                        if let url = selectedFileURL {
                            HStack {
                                Image(systemName: "doc.text")
                                Text(url.lastPathComponent)
                                    .lineLimit(1)
                                Spacer()
                                Button("Clear") {
                                    selectedFileURL = nil
                                    previewDetected = false
                                }
                                .font(.caption)
                            }
                        }
                    }
                }

                if let summary = importSummary {
                    Section("Import Results") {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Format: \(summary.detectedFormat.displayName)")
                            Text("Rows: \(summary.rowsImported)/\(summary.rowsRead) imported (\(summary.rowsSkipped) skipped)")
                            Text("Watchlist: \(summary.watchlistImported) \u{00B7} Favorites: \(summary.favoritesImported) \u{00B7} History: \(summary.historyImported) \u{00B7} Ratings: \(summary.ratingsImported)")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }

                if let error = csvImportError {
                    Section {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("IMDb Import")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    VPDismissButton("Done") { dismiss in
                        activeImportTask?.cancel()
                        activeImportTask = nil
                        dismiss()
                    }.buttonStyle(VPBarButtonStyle(isText: true))
                }
            }
            .fileImporter(
                isPresented: $isShowingPreview,
                allowedContentTypes: [.commaSeparatedText, .plainText, .text],
                allowsMultipleSelection: false
            ) { result in
                activeImportTask?.cancel()
                activeImportTask = Task {
                    switch result {
                    case .success(let urls):
                        if let url = urls.first {
                            selectedFileURL = url
                            previewDetected = true
                            isShowingPreview = false
                        }
                    case .failure(let error):
                        csvImportError = error.localizedDescription
                    }
                }
            }
        }
        .frame(minWidth: 480, minHeight: 520)
        .onDisappear {
            activeImportTask?.cancel()
            activeImportTask = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData)) { _ in
            activeImportTask?.cancel()
            activeImportTask = nil
            csvImportInFlight = false
            csvImportError = nil
            importSummary = nil
            isShowingPreview = false
            selectedFileURL = nil
            previewDetected = false
        }
    }

    @MainActor
    private func importSelectedOrPickedCSV() async {
        guard let url = selectedFileURL else {
            // Trigger file picker if nothing selected yet
            isShowingPreview = true
            return
        }

        csvImportError = nil
        importSummary = nil
        csvImportInFlight = true
        defer { csvImportInFlight = false }

        do {
            try Task.checkCancellation()
            let hasSecurityScope = url.startAccessingSecurityScopedResource()
            defer {
                if hasSecurityScope { url.stopAccessingSecurityScopedResource() }
            }
            let options = LibraryCSVImportOptions(
                destination: csvImportDestination,
                importRatings: csvImportRatings,
                promoteLikedRatingsToFavorites: csvPromoteLikedToFavorites,
                targetFolderName: IMDbCSVImportPolicy.targetFolderName(
                    importToFolder: importToFolder,
                    folderName: folderName
                )
            )

            let summary = try await appState.libraryCSVImportService.importCSV(from: url, options: options)
            importSummary = summary
        } catch is CancellationError {
            return
        } catch {
            csvImportError = error.localizedDescription
        }
    }

    nonisolated static func parseCSVLine(_ line: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuotes = false
        var index = line.startIndex
        while index < line.endIndex {
            let char = line[index]
            if char == "\"" {
                let next = line.index(after: index)
                if inQuotes, next < line.endIndex, line[next] == "\"" {
                    current.append("\"")
                    index = next
                } else {
                    inQuotes.toggle()
                }
            } else if char == "," && !inQuotes {
                result.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(char)
            }
            index = line.index(after: index)
        }
        result.append(current.trimmingCharacters(in: .whitespaces))
        return result
    }

    nonisolated static func detectColumnMappings(from headers: [String]) -> [String: String] {
        var mappings: [String: String] = [:]
        for header in headers {
            if let field = IMDbCSVImportPolicy.normalizedFieldName(header) {
                mappings[header] = field
            }
        }
        return mappings
    }
}
