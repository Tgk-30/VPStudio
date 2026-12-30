import Foundation
import Testing
@testable import VPStudio

@Suite("Reversible reset artifact transaction")
struct ReversibleFileDeletionTransactionTests {
    @Test("rollback restores every staged artifact at its original path")
    func rollbackRestoresArtifacts() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        let environments = root.appendingPathComponent("Environments", isDirectory: true)
        try fileManager.createDirectory(at: downloads, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: environments, withIntermediateDirectories: true)
        try Data("download".utf8).write(to: downloads.appendingPathComponent("movie.bin"))
        try Data("environment".utf8).write(to: environments.appendingPathComponent("room.usdz"))

        var transaction = ReversibleFileDeletionTransaction(
            targets: [
                .init(url: downloads, label: "Downloads"),
                .init(url: environments, label: "Environments"),
            ],
            fileManager: fileManager
        )
        try transaction.stage()

        #expect(!fileManager.fileExists(atPath: downloads.path))
        #expect(!fileManager.fileExists(atPath: environments.path))

        try transaction.rollback()

        #expect(fileManager.fileExists(atPath: downloads.appendingPathComponent("movie.bin").path))
        #expect(fileManager.fileExists(atPath: environments.appendingPathComponent("room.usdz").path))
        #expect(try String(contentsOf: downloads.appendingPathComponent("movie.bin"), encoding: .utf8) == "download")
    }

    @Test("commit permanently removes staged artifacts")
    func commitRemovesArtifacts() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let models = root.appendingPathComponent("Models", isDirectory: true)
        try fileManager.createDirectory(at: models, withIntermediateDirectories: true)
        try Data("model".utf8).write(to: models.appendingPathComponent("weights.bin"))

        var transaction = ReversibleFileDeletionTransaction(
            targets: [.init(url: models, label: "Models")],
            fileManager: fileManager
        )
        try transaction.stage()
        let failures = transaction.commit()

        #expect(failures.isEmpty)
        #expect(!fileManager.fileExists(atPath: models.path))
        let stagedSiblings = try fileManager.contentsOfDirectory(atPath: root.path)
            .filter { $0.hasPrefix(".vpstudio-reset-staged-") }
        #expect(stagedSiblings.isEmpty)
    }

    @Test("nested targets are covered by their staged parent")
    func nestedTargetsCollapseSafely() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let models = root.appendingPathComponent("Models", isDirectory: true)
        let snapshot = models.appendingPathComponent("snapshots/abc", isDirectory: true)
        try fileManager.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try Data("weights".utf8).write(to: snapshot.appendingPathComponent("model.bin"))

        var transaction = ReversibleFileDeletionTransaction(
            targets: [
                .init(url: snapshot, label: "Snapshot"),
                .init(url: models, label: "Models"),
            ],
            fileManager: fileManager
        )
        try transaction.stage()

        let stagedSiblings = try fileManager.contentsOfDirectory(atPath: root.path)
            .filter { $0.hasPrefix(".vpstudio-reset-staged-") }
        #expect(stagedSiblings.count == 1)

        try transaction.rollback()
        #expect(fileManager.fileExists(atPath: snapshot.appendingPathComponent("model.bin").path))
    }
}
