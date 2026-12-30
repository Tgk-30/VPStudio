import Foundation

/// Moves app-owned artifacts to same-volume sibling paths before their owning
/// database rows are deleted. Until `commit()` runs, every move is reversible.
///
/// `FileManager.moveItem` is atomic when the source and destination share a
/// volume. Staging beside the source therefore avoids the partial-delete state
/// where Downloads have disappeared but the database reset subsequently fails.
struct ReversibleFileDeletionTransaction {
    struct Target: Equatable, Sendable {
        let url: URL
        let label: String

        init(url: URL, label: String) {
            self.url = url.standardizedFileURL
            self.label = label
        }
    }

    struct CommitFailure: Equatable, Sendable {
        let stagedURL: URL
        let label: String
        let message: String
    }

    private struct Entry {
        let originalURL: URL
        let stagedURL: URL
        let label: String
    }

    private enum TransactionError: LocalizedError {
        case stagingFailed(message: String, rollbackFailures: [String])
        case rollbackFailed([String])

        var errorDescription: String? {
            switch self {
            case .stagingFailed(let message, let rollbackFailures):
                guard !rollbackFailures.isEmpty else {
                    return "Unable to stage local data for reset: \(message)"
                }
                return "Unable to stage local data for reset: \(message). Rollback also failed: \(rollbackFailures.joined(separator: " | "))"
            case .rollbackFailed(let failures):
                return "Unable to restore local data after the reset was stopped: \(failures.joined(separator: " | "))"
            }
        }
    }

    private let fileManager: FileManager
    private let targets: [Target]
    private var entries: [Entry] = []
    private var hasStaged = false

    init(targets: [Target], fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.targets = Self.collapsedTargets(targets)
    }

    mutating func stage() throws {
        guard !hasStaged else { return }
        entries.removeAll(keepingCapacity: true)

        do {
            for target in targets where fileManager.fileExists(atPath: target.url.path) {
                let stagedURL = Self.uniqueStagingURL(beside: target.url, fileManager: fileManager)
                try fileManager.moveItem(at: target.url, to: stagedURL)
                entries.append(
                    Entry(
                        originalURL: target.url,
                        stagedURL: stagedURL,
                        label: target.label
                    )
                )
            }
            hasStaged = true
        } catch {
            let primaryMessage = error.localizedDescription
            let rollbackFailures = rollbackEntries()
            entries.removeAll(keepingCapacity: false)
            hasStaged = false
            throw TransactionError.stagingFailed(
                message: primaryMessage,
                rollbackFailures: rollbackFailures
            )
        }
    }

    /// Permanently removes staged artifacts. Failure is intentionally reported
    /// per path rather than thrown: once the database transaction has committed,
    /// rolling files back would recreate data that no longer has valid rows.
    mutating func commit() -> [CommitFailure] {
        guard hasStaged else { return [] }
        var failures: [CommitFailure] = []

        for entry in entries where fileManager.fileExists(atPath: entry.stagedURL.path) {
            do {
                try fileManager.removeItem(at: entry.stagedURL)
            } catch {
                failures.append(
                    CommitFailure(
                        stagedURL: entry.stagedURL,
                        label: entry.label,
                        message: error.localizedDescription
                    )
                )
            }
        }

        entries.removeAll(keepingCapacity: false)
        hasStaged = false
        return failures
    }

    mutating func rollback() throws {
        guard hasStaged || !entries.isEmpty else { return }
        let failures = rollbackEntries()
        entries.removeAll(keepingCapacity: false)
        hasStaged = false
        if !failures.isEmpty {
            throw TransactionError.rollbackFailed(failures)
        }
    }

    private mutating func rollbackEntries() -> [String] {
        var failures: [String] = []

        for entry in entries.reversed() where fileManager.fileExists(atPath: entry.stagedURL.path) {
            do {
                // All app mutation sources are drained before reset. If an
                // unexpected writer recreated the path anyway, preserve that
                // evidence beside the staged item instead of overwriting it.
                if fileManager.fileExists(atPath: entry.originalURL.path) {
                    let conflictURL = Self.uniqueConflictURL(beside: entry.originalURL, fileManager: fileManager)
                    try fileManager.moveItem(at: entry.originalURL, to: conflictURL)
                }
                try fileManager.moveItem(at: entry.stagedURL, to: entry.originalURL)
            } catch {
                failures.append("\(entry.label): \(error.localizedDescription)")
            }
        }

        return failures
    }

    private static func collapsedTargets(_ targets: [Target]) -> [Target] {
        var uniqueByPath: [String: Target] = [:]
        for target in targets {
            uniqueByPath[target.url.path] = uniqueByPath[target.url.path] ?? target
        }

        let sorted = uniqueByPath.values.sorted {
            if $0.url.path.count == $1.url.path.count {
                return $0.url.path < $1.url.path
            }
            return $0.url.path.count < $1.url.path.count
        }

        var collapsed: [Target] = []
        for target in sorted {
            let isAlreadyCovered = collapsed.contains { parent in
                target.url.path == parent.url.path
                    || target.url.path.hasPrefix(parent.url.path + "/")
            }
            if !isAlreadyCovered {
                collapsed.append(target)
            }
        }
        return collapsed
    }

    private static func uniqueStagingURL(beside originalURL: URL, fileManager: FileManager) -> URL {
        uniqueSiblingURL(
            beside: originalURL,
            prefix: ".vpstudio-reset-staged-",
            fileManager: fileManager
        )
    }

    private static func uniqueConflictURL(beside originalURL: URL, fileManager: FileManager) -> URL {
        uniqueSiblingURL(
            beside: originalURL,
            prefix: ".vpstudio-reset-conflict-",
            fileManager: fileManager
        )
    }

    private static func uniqueSiblingURL(
        beside originalURL: URL,
        prefix: String,
        fileManager: FileManager
    ) -> URL {
        let parent = originalURL.deletingLastPathComponent()
        while true {
            let candidate = parent.appendingPathComponent(prefix + UUID().uuidString)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
    }
}
