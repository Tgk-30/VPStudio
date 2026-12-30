import Foundation

enum LibraryTitleListImportError: LocalizedError {
    case inputTooLarge, tooManyRows, noTitles, noProvider, staleReview

    var errorDescription: String? {
        switch self {
        case .inputTooLarge: "Choose a list under 512 KB."
        case .tooManyRows: "Split this list into groups of up to 500 titles."
        case .noTitles: "No usable titles found. Paste one title per line, or use a CSV with a Title or Name column."
        case .noProvider: "Connect a movie and TV catalog in Settings → Movie & TV Metadata to match these titles."
        case .staleReview: "App data changed. Match the list again before saving."
        }
    }
}

struct LibraryTitleListEntry: Identifiable, Hashable, Sendable {
    let id: Int
    let title: String
    let year: Int?
    let type: MediaType?
}

struct LibraryTitleListDraft: Sendable, Equatable {
    let entries: [LibraryTitleListEntry]
    let skippedRows: Int
    let suggestedFolderName: String?
}

struct LibraryTitleListMatch: Identifiable, Sendable, Equatable {
    let entry: LibraryTitleListEntry
    let options: [MediaPreview]
    let lookupFailed: Bool
    var selectedID: String?
    var id: Int { entry.id }
    var selected: MediaPreview? { options.first { $0.id == selectedID } }
}

struct LibraryTitleListImportSummary: Sendable, Equatable {
    let added: Int
    let alreadySaved: Int
    let folderName: String?
}

enum LibraryTitleListImport {
    static let maxInputBytes = 512 * 1_024
    static let maxRows = 500
    static let maxConcurrentLookups = 4
    static let maxCandidates = 6

    private struct EntryKey: Hashable {
        let title: String
        let year: Int?
        let type: MediaType?
    }

    static func parse(_ text: String, fileName: String? = nil) throws -> LibraryTitleListDraft {
        guard text.utf8.count <= maxInputBytes else { throw LibraryTitleListImportError.inputTooLarge }
        let text = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let firstLine = text.split(whereSeparator: \.isNewline).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let header = firstLine?.split(separator: ",").map { LibraryCSVImportService.normalizeHeader(String($0)) } ?? []
        let titleKeys = ["title", "name", "titlename", "primarytitle"]
        let csvKeys = ["year", "releaseyear", "releasedate", "letterboxduri", "const", "titletype", "mediatype", "type", "listname"]
        let isCSV = fileName.map { ($0 as NSString).pathExtension.lowercased() == "csv" } == true
            || (titleKeys.contains { header.contains($0) } && csvKeys.contains { header.contains($0) })
        var entries: [LibraryTitleListEntry] = []
        var seen: Set<EntryKey> = []
        var skipped = 0, rows = 0
        var folder: String?

        func collect(_ rawTitle: String, year: Int?, type: MediaType?) {
            let title = rawTitle.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !title.isEmpty, title.count <= 300,
                  !title.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  seen.insert(.init(title: titleKey(title), year: year, type: type)).inserted else {
                skipped += 1
                return
            }
            entries.append(.init(id: rows, title: title, year: year, type: type))
        }

        func nextRow() throws {
            try Task.checkCancellation()
            rows += 1
            guard rows <= maxRows else { throw LibraryTitleListImportError.tooManyRows }
        }

        if isCSV {
            var titleColumn: Int?, yearColumn: Int?, typeColumn: Int?, folderColumn: Int?
            var isLetterboxd = false
            try LibraryCSVImportService.forEachCSVRecord(in: text, rejectsUnclosedQuotes: true) { index, fields in
                if index == 0 {
                    let keys = fields.map(LibraryCSVImportService.normalizeHeader)
                    func column(_ names: [String]) -> Int? { names.lazy.compactMap { keys.firstIndex(of: $0) }.first }
                    titleColumn = column(titleKeys)
                    guard titleColumn != nil, !keys.contains("vpstudiohistoryversion") else {
                        throw LibraryCSVImportError.missingHeader
                    }
                    yearColumn = column(["year", "releaseyear", "releasedate"])
                    typeColumn = column(["titletype", "mediatype", "type", "kind"])
                    folderColumn = column(["listname", "list", "collection"])
                    isLetterboxd = keys.contains("letterboxduri")
                    return true
                }
                try nextRow()
                func field(_ column: Int?) -> String {
                    guard let column, fields.indices.contains(column) else { return "" }
                    return fields[column].trimmingCharacters(in: .whitespacesAndNewlines)
                }
                let yearField = field(yearColumn)
                let year = parseYear(yearField)
                let typeField = LibraryCSVImportService.normalizeHeader(field(typeColumn))
                guard (yearField.isEmpty || year != nil), !typeField.contains("episode") else {
                    skipped += 1
                    return true
                }
                let type: MediaType? = switch typeField {
                case "movie", "film", "tvmovie", "short", "video": .movie
                case "series", "tv", "tvshow", "tvseries", "miniseries", "tvminiseries": .series
                default: nil
                }
                collect(field(titleColumn), year: year, type: type)
                if folder == nil { folder = sanitizedFolderName(field(folderColumn)) }
                return true
            }
            if folder == nil, let fileName {
                folder = sanitizedFolderName((fileName as NSString).deletingPathExtension)
            }
            if folder == nil, isLetterboxd { folder = "Letterboxd Import" }
        } else {
            for line in text.split(whereSeparator: \.isNewline) {
                let title = line.trimmingCharacters(in: .whitespaces)
                guard !title.isEmpty else { continue }
                try nextRow()
                if let suffix = title.range(of: #"\s*\([0-9]{4}\)$|\s*\[[0-9]{4}\]$|,\s*[0-9]{4}$"#, options: .regularExpression),
                   let year = parseYear(title[suffix].filter(\.isNumber)) {
                    collect(String(title[..<suffix.lowerBound]), year: year, type: nil)
                } else {
                    collect(title, year: nil, type: nil)
                }
            }
        }
        guard !entries.isEmpty else { throw LibraryTitleListImportError.noTitles }
        return .init(entries: entries, skippedRows: skipped, suggestedFolderName: folder)
    }

    static func loadFile(_ url: URL) throws -> String {
        guard url.isFileURL else { throw LibraryCSVImportError.unreadableFile }
        let scope = url.startAccessingSecurityScopedResource()
        defer { if scope { url.stopAccessingSecurityScopedResource() } }
        return try LibraryCSVImportService.readCSVText(from: url, maximumBytes: maxInputBytes)
    }

    static func sanitizedFolderName(_ name: String) -> String? {
        let cleaned = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !cleaned.isEmpty, !cleaned.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return String(cleaned.prefix(80))
    }

    private static func parseYear(_ value: String) -> Int? {
        guard value.count == 4 || value.dropFirst(4).first == "-",
              let year = Int(value.prefix(4)), (1870...2200).contains(year) else { return nil }
        return year
    }

    private static func titleKey(_ title: String) -> String {
        title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    static func canonicalCandidate(_ candidate: MediaPreview) -> MediaPreview? {
        guard !candidate.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, candidate.episodeId == nil,
              candidate.type == .movie || candidate.type == .series else { return nil }
        var candidate = candidate
        if let imdb = IMDbIdentifierPolicy.canonicalMediaID(from: candidate.id, type: candidate.type) {
            candidate.id = imdb
        } else if let tmdb = MetadataProviderIdentifierPolicy.tmdbID(from: candidate.id), tmdb > 0,
                  candidate.id == "tmdb-\(tmdb)" || candidate.id == "\(candidate.type.rawValue)-tmdb-\(tmdb)" {
            candidate.id = "\(candidate.type.rawValue)-tmdb-\(tmdb)"
            candidate.tmdbId = tmdb
        } else {
            return nil
        }
        return candidate
    }

    static func review(_ entry: LibraryTitleListEntry, candidates: [MediaPreview]) -> LibraryTitleListMatch {
        var seen: Set<String> = []
        let eligible = candidates.compactMap(canonicalCandidate).filter {
            (entry.type == nil || entry.type == $0.type) && seen.insert($0.id).inserted
        }
        let exact = eligible.filter {
            titleKey($0.title) == titleKey(entry.title) && (entry.year == nil || entry.year == $0.year)
        }
        let exactIDs = Set(exact.map(\.id))
        let ranked = exact + eligible.filter { !exactIDs.contains($0.id) }
        return .init(entry: entry, options: Array(ranked.prefix(maxCandidates)), lookupFailed: false,
            selectedID: exact.count == 1 ? exact.first?.id : nil)
    }

    typealias Lookup = @Sendable (LibraryTitleListEntry) async throws -> [MediaPreview]

    static func match(_ entries: [LibraryTitleListEntry], lookup: @escaping Lookup,
                      onProgress: @MainActor (Int) -> Void) async throws -> [LibraryTitleListMatch] {
        try await withThrowingTaskGroup(of: LibraryTitleListMatch.self) { group in
            var remaining = entries.makeIterator()
            func enqueue(_ entry: LibraryTitleListEntry) {
                group.addTask {
                    do {
                        return try await review(entry, candidates: lookup(entry))
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        try Task.checkCancellation()
                        return .init(entry: entry, options: [], lookupFailed: true, selectedID: nil)
                    }
                }
            }
            for _ in 0..<maxConcurrentLookups {
                if let entry = remaining.next() { enqueue(entry) }
            }
            var results: [LibraryTitleListMatch] = []
            while let result = try await group.next() {
                try Task.checkCancellation()
                results.append(result)
                await onProgress(results.count)
                if let entry = remaining.next() { enqueue(entry) }
            }
            return results.sorted { $0.id < $1.id }
        }
    }
}
