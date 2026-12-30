import Foundation
import Observation

struct DebridListScope: Identifiable {
    let id = UUID()
    let identity: DebridCloudTransferConnection.Identity
    let visible: [DebridCloudTransfer]
    let loadedHashes: Set<String>
    let isRefined: Bool
    let hasMore: Bool
    var selectedOnly = false
}

@MainActor @Observable
final class DebridHashListModel: Identifiable {
    typealias Entry = DebridHashList.Entry
    typealias Connection = () async throws -> DebridCloudTransferConnection

    enum Page { case start, assistant, share, review, results }
    enum Outcome: String { case added = "Added", rejected = "Declined", uncertain = "Check provider" }
    struct Approval: Identifiable {
        let id = UUID()
        let entries: [Entry]
    }

    let scope: DebridListScope
    let export: DebridHashList
    private(set) var page = Page.start
    private(set) var entries: [Entry] = []
    private(set) var selection = Set<String>()
    private(set) var omitted = 0
    private(set) var unresolved: [String] = []
    private(set) var notice: String?
    private(set) var copied = false
    private(set) var busy = false
    private(set) var isStopping = false
    private(set) var outcomes: [String: Outcome] = [:]
    private(set) var addedCount = 0
    private(set) var current: String?
    private(set) var approval: Approval?
    private(set) var attemptedImport = false
    private(set) var isValid = true
    private var known: Set<String>
    var includeNames = false {
        didSet { copied = false }
    }

    init(scope: DebridListScope) {
        self.scope = scope
        self.export = DebridHashList(transfers: scope.visible)
        self.known = scope.loadedHashes
        if scope.selectedOnly { showExport() }
    }

    func invalidate() {
        isValid = false
        approval = nil
        isStopping = true
    }

    private func requireCurrent() throws {
        try Task.checkCancellation()
        guard isValid else { throw CancellationError() }
    }

    private func checked(_ connection: Connection) async throws -> DebridCloudTransferConnection {
        try requireCurrent()
        let saved = try await connection()
        try requireCurrent()
        guard saved.identity == scope.identity, saved.provider.serviceType == scope.identity.account.service else {
            throw DebridHashList.Failure.changed
        }
        return saved
    }

    func back() {
        guard !busy, isValid, !scope.selectedOnly else { return }
        page = .start
        notice = nil
        copied = false
        approval = nil
        includeNames = false
        outcomes = [:]
        addedCount = 0
        entries = []
        unresolved = []
        selection = []
        omitted = 0
    }

    func showAssistant() {
        guard !busy, isValid, page == .start else { return }
        notice = nil
        page = .assistant
    }

    func showExport() {
        guard !busy, isValid, page == .start, !export.entries.isEmpty else { return }
        present(export, on: .share)
    }

    private func present(_ list: DebridHashList, on destination: Page) {
        entries = list.entries
        omitted = list.omitted
        selection = Set(entries.map(\.id))
        page = destination
        notice = nil
    }

    func paste(_ value: String) async {
        guard !busy, isValid, page == .start else { return }
        busy = true
        defer { busy = false }
        do {
            let parsed = try await DebridHashList.parse(value)
            try requireCurrent()
            let fresh = parsed.entries.filter { !known.contains($0.id) }
            guard !fresh.isEmpty else {
                notice = "Every valid transfer is already loaded or was submitted in this visit."
                return
            }
            present(.init(candidates: fresh), on: .review)
            omitted = parsed.omitted + parsed.entries.count - fresh.count
        } catch DebridHashList.Failure.tooLarge {
            notice = "This list is too large. Ask for a smaller selection."
        } catch {
            notice = "Paste a complete YAWF Stream list or one 40-character hash per line."
        }
    }

    func toggle(_ entry: Entry) {
        guard canEdit, entries.contains(entry) else { return }
        copied = false
        if !selection.insert(entry.id).inserted { selection.remove(entry.id) }
    }

    func toggleAll() {
        guard canEdit else { return }
        copied = false
        selection = selection.count == entries.count ? [] : Set(entries.map(\.id))
    }

    private var canEdit: Bool { isValid && !busy && approval == nil && (page == .share || page == .review) }
    private var selected: [Entry] { entries.filter { selection.contains($0.id) } }

    func copy(connection: Connection, write: (String) -> Void) async {
        guard canEdit, page == .share, !selection.isEmpty else { return }
        notice = nil
        busy = true
        copied = false
        defer { busy = false }
        do {
            let encoded = try await DebridHashList.encode(selected, includeNames: includeNames)
            _ = try await checked(connection)
            write(encoded)
            copied = true
        } catch DebridHashList.Failure.tooLarge {
            notice = "Too large to copy. Try fewer transfers or turn off names."
        } catch {
            notice = "Nothing copied. Refresh the account and try again."
        }
    }

    func prepareApproval() {
        guard canEdit, page == .review, !selection.isEmpty else { return }
        let confirmation = Approval(entries: selected)
        approval = confirmation
    }

    func cancelApproval() {
        approval = nil
    }

    func stopAfterCurrent() {
        guard page == .results, busy else { return }
        isStopping = true
    }

    func submit(_ confirmed: Approval, connection: Connection) async {
        guard isValid, !busy, page == .review, approval?.id == confirmed.id,
              approval?.entries == confirmed.entries, confirmed.entries == selected else { return }
        cancelApproval()
        page = .results
        busy = true
        isStopping = false
        entries = confirmed.entries
        selection = []
        notice = nil
        defer {
            busy = false
            current = nil
        }
        // Recheck the exact saved account between writes. Never retry an
        // ambiguous add or follow it with a second mutation to select files.
        for entry in entries {
            guard !isStopping, !Task.isCancelled, isValid else { break }
            let provider: any DebridCloudTransferAdding
            do {
                let saved = try await checked(connection)
                guard let adding = saved.provider as? any DebridCloudTransferAdding else {
                    throw DebridHashList.Failure.changed
                }
                provider = adding
            } catch {
                notice = "The account could not be verified. Refresh before adding anything else."
                break
            }
            guard !isStopping, !Task.isCancelled, isValid else { break }
            attemptedImport = true
            current = entry.id
            do {
                try await provider.addCloudTransfer(entry)
                outcomes[entry.id] = .added
                addedCount += 1
                known.insert(entry.id)
            } catch DebridError.httpError(400, _), DebridError.httpError(422, _),
                    DebridError.unavailableForLegalReasons, DebridError.httpError(451, _) {
                outcomes[entry.id] = .rejected
            } catch DebridError.rateLimited, DebridError.unauthorized, DebridError.httpError(403, _) {
                outcomes[entry.id] = .rejected
                notice = "Your provider paused or refused requests. Check the account before continuing."
                break
            } catch {
                outcomes[entry.id] = .uncertain
                known.insert(entry.id)
                notice = "Stopped because the provider didn't confirm a transfer. Check your cloud before retrying."
                break
            }
            current = nil
        }
    }

    func generate(prompt: String, count: Int,
                  recommend: (String, Int) async throws -> [AIMovieRecommendation],
                  search: (String, MediaType) async throws -> [TorrentResult], connection: Connection) async {
        let query = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValid, !busy, page == .assistant, (1...20).contains(count),
              !query.isEmpty, query.utf8.count <= 2048 else { return }
        busy = true
        defer { busy = false }
        notice = nil
        unresolved = []
        do {
            _ = try await checked(connection)
            let suggestions = try await recommend(query, count)
            try requireCurrent()
            var matches: [Entry] = []
            for item in suggestions.prefix(count) {
                try requireCurrent()
                let label = DebridCloudTransfer.displayText(item.title) ?? ""
                guard !label.isEmpty, !label.contains("://"), !label.contains("?") else { continue }
                let title = item.year.map { "\(label) \($0)" } ?? label
                let results: [TorrentResult]
                do { results = try await search(title, item.type) }
                catch is CancellationError { throw CancellationError() }
                catch { unresolved.append(title); continue }
                let candidates = Self.candidates(for: item, results: results)
                guard !candidates.isEmpty else { unresolved.append(title); continue }
                let source = try await checked(connection)
                let hashes = candidates.map(\.id)
                let cache = (try? await source.provider.checkCache(hashes: hashes)) ?? [:]
                try requireCurrent()
                let preferred = candidates.first { if case .cached = cache[$0.id] { return true }; return false }
                matches.append(preferred ?? candidates[0])
            }
            _ = try await checked(connection)
            let result = DebridHashList(candidates: matches)
            guard !result.entries.isEmpty else { throw DebridHashList.Failure.noMatches }
            present(result, on: .share)
        } catch DebridHashList.Failure.noIndexers {
            notice = "Enable a source in Indexers before making a list."
        } catch DebridHashList.Failure.noMatches {
            notice = "No matching transfers found. Try different titles or check your indexers."
        } catch {
            notice = "Couldn’t build this list. Check the selected assistant and account."
        }
    }

    /// Only real, local indexer results may enter a list. An AI suggestion
    /// is a search term, not authority for a hash or playback URL.
    static func candidates(for item: AIMovieRecommendation, results: [TorrentResult]) -> [Entry] {
        func words(_ value: String) -> [String] {
            value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        let name = words(item.title)
        guard !name.isEmpty else { return [] }
        var seen = Set<String>()
        var matches: [Entry] = []
        for row in results.filter({ $0.resolutionAuthority == .localDebrid && $0.directStreamURL == nil })
            .sorted(by: { $0.seeders > $1.seeders }) {
            let release = words(String(row.title.prefix(240)))
            guard release.starts(with: name) else { continue }
            if let next = release.dropFirst(name.count).first {
                let releaseYear = next.count == 4 && Int(next).map { (1888...2100).contains($0) } == true
                let episode = item.type == .series && EpisodeTokenMatcher.context(fromQuery: row.title) != nil
                let quality = ["720p", "1080p", "2160p", "4k"].contains(next)
                guard (releaseYear && (item.year == nil || item.year == Int(next))) || quality || episode else { continue }
            }
            guard let entry = Entry(hash: row.infoHash, name: row.title),
                  entry.name != nil, seen.insert(entry.id).inserted else { continue }
            matches.append(entry)
            if matches.count == 24 { break }
        }
        return matches
    }
}
