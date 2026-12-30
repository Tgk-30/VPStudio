import Foundation
import Synchronization
import Testing
@testable import VPStudio

@Suite(.serialized)
struct EnvironmentCatalogTests {
    // Mocked fetches still validate destinations; numeric public fixtures avoid external DNS.

    @Test func importAndFetchEnvironmentAssetRoundTrip() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-import.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true }
        )
        try await manager.bootstrapCuratedAssets()

        let source = rootDir.appendingPathComponent("my-space.usdz")
        try Data("fake-usdz".utf8).write(to: source)

        let imported = try await manager.importEnvironment(from: source)
        let fetched = try await manager.fetchAssets()

        #expect(imported.sourceType == .imported)
        #expect(fetched.contains(where: { $0.id == imported.id }))
        #expect(FileManager.default.fileExists(atPath: imported.assetPath))
    }

    @Test func bootstrapSeedsBundledSkyDomeDefault() async throws {
        // Previously asserted there were NO bundled defaults (the empty-catalog state that
        // left Environments broken out of the box). The bundled SkyDome is now seeded so a
        // fresh install has at least one activatable immersive environment.
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-bootstrap.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true)
        )
        try await manager.bootstrapCuratedAssets()

        let assets = try await manager.fetchAssets()
        let bundled = assets.filter { $0.sourceType == .bundled }
        #expect(bundled.contains { $0.id == EnvironmentCatalogManager.bundledSkyDomeID })
    }

    @Test func bootstrapRemovesStaleBundledAssetsButPreservesImported() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-stale.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let envDir = rootDir.appendingPathComponent("env", isDirectory: true)

        // Insert a fake old bundled asset that should be cleaned up
        let staleAsset = EnvironmentAsset(
            id: "builtin-theater",
            name: "Cinema Theater",
            sourceType: .bundled,
            assetPath: "theater",
            licenseName: "VPStudio Built-In",
            sourceAttributionURL: nil,
            previewImagePath: nil
        )
        try await database.saveEnvironmentAsset(staleAsset)

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: envDir,
            assetValidator: { _ in true }
        )

        // Import a real asset that should survive bootstrap
        let source = rootDir.appendingPathComponent("keeper.hdr")
        try Data("fake-hdr".utf8).write(to: source)
        let imported = try await manager.importEnvironment(from: source)

        try await manager.bootstrapCuratedAssets()

        let assets = try await manager.fetchAssets()
        #expect(!assets.contains(where: { $0.id == "builtin-theater" }), "Stale bundled theater should be removed")
        #expect(assets.contains(where: { $0.id == imported.id }), "Imported asset should survive bootstrap")
    }

    @Test func unsupportedFileTypeIsRejected() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-invalid-type.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true)
        )

        let source = rootDir.appendingPathComponent("bad.txt")
        try Data("invalid".utf8).write(to: source)

        do {
            _ = try await manager.importEnvironment(from: source)
            Issue.record("Expected EnvironmentCatalogError.unsupportedFileType")
        } catch let error as EnvironmentCatalogError {
            if case .unsupportedFileType = error {
                return
            }
            Issue.record("Unexpected EnvironmentCatalogError: \(error)")
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }
    }

    @Test func errorDescriptionsExplainEachFailureMode() {
        #expect(EnvironmentCatalogError.unsupportedFileType.errorDescription?.contains(".hdr") == true)
        #expect(EnvironmentCatalogError.missingFile.errorDescription?.contains("could not be read") == true)
        #expect(EnvironmentCatalogError.invalidAsset.errorDescription?.contains("could not be loaded") == true)
        #expect(EnvironmentCatalogError.downloadFailed("offline").errorDescription?.contains("offline") == true)
    }

    @Test func defaultValidatorRejectsMalformedRealityKitAssetsOnEveryPlatform() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-default-validator-reality.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true)
        )

        for fileExtension in ["reality", "usdz"] {
            let source = rootDir.appendingPathComponent("malformed.\(fileExtension)")
            try Data("non-empty malformed RealityKit placeholder".utf8).write(to: source)

            do {
                _ = try await manager.importEnvironment(from: source)
                Issue.record("Expected invalid asset error for .\(fileExtension)")
            } catch EnvironmentCatalogError.invalidAsset {
                #expect(Bool(true))
            } catch {
                Issue.record("Unexpected error for .\(fileExtension): \(error)")
            }
        }
    }

    @Test func defaultValidatorRejectsEmptySupportedAsset() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-default-validator-empty.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true)
        )

        let source = rootDir.appendingPathComponent("empty.usdz")
        try Data().write(to: source)

        do {
            _ = try await manager.importEnvironment(from: source)
            Issue.record("Expected invalid asset for empty file")
        } catch EnvironmentCatalogError.invalidAsset {
            #expect(Bool(true))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func defaultValidatorRejectsInvalidHDRImageData() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-default-validator-hdr.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true)
        )

        let source = rootDir.appendingPathComponent("not-image.hdr")
        try Data("not an actual hdr image".utf8).write(to: source)

        do {
            _ = try await manager.importEnvironment(from: source)
            Issue.record("Expected invalid asset for non-image HDR data")
        } catch EnvironmentCatalogError.invalidAsset {
            #expect(Bool(true))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func hdrFileTypeIsAccepted() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-hdr-type.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true }
        )

        let source = rootDir.appendingPathComponent("cinema.hdr")
        try Data("fake-hdr-data".utf8).write(to: source)

        let imported = try await manager.importEnvironment(from: source)
        #expect(imported.sourceType == .imported)
        #expect(imported.assetPath.hasSuffix(".hdr"))
    }

    @Test func exrFileTypeIsAccepted() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-exr-type.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true }
        )

        let source = rootDir.appendingPathComponent("skybox.exr")
        try Data("fake-exr-data".utf8).write(to: source)

        let imported = try await manager.importEnvironment(from: source)
        #expect(imported.sourceType == .imported)
        #expect(imported.assetPath.hasSuffix(".exr"))
    }

    @Test func invalidRealityAssetIsRejectedByValidator() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-invalid-validator.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in false }
        )

        let source = rootDir.appendingPathComponent("bad.usdz")
        try Data("not-loadable".utf8).write(to: source)

        do {
            _ = try await manager.importEnvironment(from: source)
            Issue.record("Expected EnvironmentCatalogError.invalidAsset")
        } catch let error as EnvironmentCatalogError {
            if case .invalidAsset = error {
                return
            }
            Issue.record("Unexpected EnvironmentCatalogError: \(error)")
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }
    }

    @Test func deletingActiveImportedEnvironmentClearsActiveSelection() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-fallback.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true }
        )

        let source1 = rootDir.appendingPathComponent("first.reality")
        try Data("fake-reality-1".utf8).write(to: source1)
        let source2 = rootDir.appendingPathComponent("second.reality")
        try Data("fake-reality-2".utf8).write(to: source2)

        let first = try await manager.importEnvironment(from: source1)
        let second = try await manager.importEnvironment(from: source2)
        try await manager.activateAsset(id: first.id)
        try await manager.deleteAsset(id: first.id)

        let active = try await manager.activeAsset()
        #expect(active == nil, "Deleting the active asset should leave Apple Environment selected")
        #expect(try await manager.fetchAssets().contains { $0.id == second.id })
    }

    @Test func bundledAssetWithNoExtensionRoutesToCustomEnvironment() async throws {
        let (database, _) = try await makeDatabase(named: "environment-catalog-bundled-routing.sqlite")

        let bundled = EnvironmentAsset(
            id: "b1",
            name: "Some Bundled",
            sourceType: .bundled,
            assetPath: "some-asset",
            isActive: true
        )

        let manager = EnvironmentCatalogManager(database: database)
        let spaceID = await manager.immersiveSpaceID(for: bundled)
        #expect(spaceID == "customEnvironment")
    }

    @Test func importedHdrRoutesToHdriSkyboxImmersiveSpace() async throws {
        let (database, _) = try await makeDatabase(named: "environment-catalog-hdr-routing.sqlite")

        let imported = EnvironmentAsset(
            id: "i1",
            name: "Imported HDRI",
            sourceType: .imported,
            assetPath: "/tmp/cinema.hdr",
            isActive: false
        )

        let manager = EnvironmentCatalogManager(database: database)
        let spaceID = await manager.immersiveSpaceID(for: imported)
        #expect(spaceID == "hdriSkybox")
    }

    @Test func importedExrRoutesToHdriSkyboxImmersiveSpace() async throws {
        let (database, _) = try await makeDatabase(named: "environment-catalog-exr-routing.sqlite")

        let imported = EnvironmentAsset(
            id: "i2",
            name: "Imported EXR",
            sourceType: .imported,
            assetPath: "/tmp/skybox.exr",
            isActive: false
        )

        let manager = EnvironmentCatalogManager(database: database)
        let spaceID = await manager.immersiveSpaceID(for: imported)
        #expect(spaceID == "hdriSkybox")
    }

    @Test func importedUsdzRoutesToCustomEnvironmentImmersiveSpace() async throws {
        let (database, _) = try await makeDatabase(named: "environment-catalog-usdz-routing.sqlite")

        let imported = EnvironmentAsset(
            id: "i3",
            name: "Imported USDZ",
            sourceType: .imported,
            assetPath: "/tmp/model.usdz",
            isActive: false
        )

        let manager = EnvironmentCatalogManager(database: database)
        let spaceID = await manager.immersiveSpaceID(for: imported)
        #expect(spaceID == "customEnvironment")
    }

    @Test func importedRealityRoutesToCustomEnvironmentImmersiveSpace() async throws {
        let (database, _) = try await makeDatabase(named: "environment-catalog-reality-routing.sqlite")

        let imported = EnvironmentAsset(
            id: "i4",
            name: "Imported Reality",
            sourceType: .imported,
            assetPath: "/tmp/scene.reality",
            isActive: false
        )

        let manager = EnvironmentCatalogManager(database: database)
        let spaceID = await manager.immersiveSpaceID(for: imported)
        #expect(spaceID == "customEnvironment")
    }

    @Test func onlinePresetsContainPolyHavenHDRIs() {
        let presets = EnvironmentCatalogManager.onlinePresets
        #expect(!presets.isEmpty)
        #expect(presets.allSatisfy { $0.provider == .polyHaven })
        #expect(
            presets.allSatisfy {
                let ext = $0.downloadURL.pathExtension.lowercased()
                return ext == "hdr" || ext == "exr"
            }
        )
    }

    @Test func remoteImportRoundTripPersistsMetadata() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-remote-import.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("remote-hdr".utf8), response)
            }
        )

        let imported = try await manager.importEnvironment(
            fromRemote: URL(string: "https://dl.polyhaven.org/file/test.hdr")!,
            preferredName: "Remote HDRI",
            licenseName: "CC0 1.0 Universal",
            sourceAttributionURL: "https://polyhaven.com/a/test",
            previewImagePath: nil
        )
        let assets = try await manager.fetchAssets()
        let stored = assets.first(where: { $0.id == imported.id })

        #expect(stored != nil)
        #expect(stored?.name == "Remote HDRI")
        #expect(stored?.licenseName == "CC0 1.0 Universal")
        #expect(stored?.sourceAttributionURL == "https://polyhaven.com/a/test")
        #expect(FileManager.default.fileExists(atPath: imported.assetPath))
    }

    @Test func curatedPresetImportIsDeduplicatedByNameAndSource() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-curated-dedupe.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("remote-hdr-data".utf8), response)
            }
        )

        guard let preset = EnvironmentCatalogManager.onlinePresets.first else {
            Issue.record("Expected at least one online preset")
            return
        }

        let first = try await manager.importCuratedPreset(preset)
        let second = try await manager.importCuratedPreset(preset)
        let imported = try await manager.fetchAssets().filter {
            $0.sourceType == .imported
                && $0.name == preset.name
                && $0.sourceAttributionURL == preset.sourceAttributionURL
        }

        #expect(first.id == second.id)
        #expect(imported.count == 1)
    }

    @Test func remoteImportWithHTTPErrorThrowsDownloadFailed() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-http-error.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!
                return (Data(), response)
            }
        )

        do {
            _ = try await manager.importEnvironment(
                fromRemote: URL(string: "https://8.8.8.8/missing.hdr")!
            )
            Issue.record("Expected download failure")
        } catch let error as EnvironmentCatalogError {
            if case .downloadFailed = error {
                return
            }
            Issue.record("Expected downloadFailed, got \(error)")
        }
    }

    @Test func remoteImportWithFetcherErrorWrapsDownloadFailure() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-fetch-error.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        enum FetchError: Error { case offline }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { _ in throw FetchError.offline }
        )

        do {
            _ = try await manager.importEnvironment(
                fromRemote: URL(string: "https://8.8.8.8/offline.hdr")!
            )
            Issue.record("Expected download failure")
        } catch let error as EnvironmentCatalogError {
            if case .downloadFailed(let reason) = error {
                #expect(!reason.isEmpty)
            } else {
                Issue.record("Expected downloadFailed, got \(error)")
            }
        }
    }

    @Test func remoteImportRejectsUnsupportedExtensionBeforeFetching() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-remote-bad-ext.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                Issue.record("Unsupported extension should not fetch: \(url)")
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("bad".utf8), response)
            }
        )

        do {
            _ = try await manager.importEnvironment(
                fromRemote: URL(string: "https://8.8.8.8/not-supported.txt")!
            )
            Issue.record("Expected unsupported file type")
        } catch EnvironmentCatalogError.unsupportedFileType {
            #expect(Bool(true))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func remoteImportWithEmptyDataThrowsDownloadFailed() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-empty-data.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data(), response)
            }
        )

        do {
            _ = try await manager.importEnvironment(
                fromRemote: URL(string: "https://8.8.8.8/empty.hdr")!
            )
            Issue.record("Expected download failure for empty data")
        } catch let error as EnvironmentCatalogError {
            if case .downloadFailed = error {
                return
            }
            Issue.record("Expected downloadFailed, got \(error)")
        }
    }

    @Test func remoteImportInvalidAssetCleansTemporaryFileAndPersistsNothing() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-remote-invalid-cleanup.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let envDir = rootDir.appendingPathComponent("env", isDirectory: true)
        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: envDir,
            assetValidator: { _ in false },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("remote-invalid-hdr".utf8), response)
            }
        )

        do {
            _ = try await manager.importEnvironment(
                fromRemote: URL(string: "https://8.8.8.8/invalid.hdr")!
            )
            Issue.record("Expected invalid asset")
        } catch EnvironmentCatalogError.invalidAsset {
            #expect(Bool(true))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        let assets = try await manager.fetchAssets()
        #expect(assets.isEmpty)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: envDir.path)) ?? []
        #expect(files.isEmpty)
    }

    @Test func missingLocalFileThrowsMissingFile() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-missing-file.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true)
        )

        let nonexistent = rootDir.appendingPathComponent("doesnt-exist.hdr")

        do {
            _ = try await manager.importEnvironment(from: nonexistent)
            Issue.record("Expected EnvironmentCatalogError.missingFile")
        } catch let error as EnvironmentCatalogError {
            if case .missingFile = error {
                return
            }
            Issue.record("Expected missingFile, got \(error)")
        }
    }

    @Test func importWithYawOffsetPersistsThroughRoundTrip() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-yaw-offset.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("fake-hdr".utf8), response)
            }
        )

        let imported = try await manager.importEnvironment(
            fromRemote: URL(string: "https://8.8.8.8/cinema.hdr")!,
            preferredName: "Cinema",
            licenseName: "CC0",
            sourceAttributionURL: "https://example.com",
            previewImagePath: nil,
            hdriYawOffset: 45.0
        )

        let assets = try await manager.fetchAssets()
        let stored = assets.first(where: { $0.id == imported.id })

        #expect(stored != nil)
        #expect(stored?.hdriYawOffset == 45.0)
    }

    @Test func importWithNilYawOffsetNormalizesToZero() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-yaw-nil.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("fake-hdr".utf8), response)
            }
        )

        let imported = try await manager.importEnvironment(
            fromRemote: URL(string: "https://8.8.8.8/sky.hdr")!,
            preferredName: "Sky"
        )

        let assets = try await manager.fetchAssets()
        let stored = assets.first(where: { $0.id == imported.id })

        #expect(stored != nil)
        #expect(stored?.hdriYawOffset == 0)
    }

    @Test func curatedPresetPassesYawOffsetThrough() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-curated-yaw.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("fake-hdr-preset".utf8), response)
            }
        )

        let preset = CuratedEnvironmentPreset(
            id: "yaw-test",
            name: "Yaw Test Cinema",
            description: "Test preset with yaw offset",
            provider: .polyHaven,
            downloadURL: URL(string: "https://dl.polyhaven.org/file/test_yaw.hdr")!,
            sourceAttributionURL: "https://polyhaven.com/a/test_yaw",
            licenseName: "CC0 1.0 Universal",
            defaultHdriYawOffset: -30.0
        )

        let imported = try await manager.importCuratedPreset(preset)
        let assets = try await manager.fetchAssets()
        let stored = assets.first(where: { $0.id == imported.id })

        #expect(stored != nil)
        #expect(stored?.hdriYawOffset == -30.0)
    }

    @Test func localImportDefaultsYawOffsetToZero() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-local-yaw.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true }
        )

        let source = rootDir.appendingPathComponent("local.hdr")
        try Data("fake-hdr".utf8).write(to: source)

        let imported = try await manager.importEnvironment(from: source)
        #expect(imported.hdriYawOffset == 0, "Local imports should default to zero yaw offset")
    }

    @Test func importUsesFallbackNameWhenPreferredNameIsBlank() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-name-fallback.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("remote-hdr".utf8), response)
            }
        )

        let imported = try await manager.importEnvironment(
            fromRemote: URL(string: "https://8.8.8.8/My%20Cinema.hdr")!,
            preferredName: "   "
        )

        #expect(imported.name == "My Cinema")
    }

    @Test func hdriYawOffsetDatabaseMigrationAddsColumn() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-migration-yaw.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        // Save an asset with yaw offset to confirm column exists after migration
        let asset = EnvironmentAsset(
            id: "migration-test",
            name: "Migration Test",
            sourceType: .imported,
            assetPath: "/tmp/test.hdr",
            hdriYawOffset: 180.0
        )
        try await database.saveEnvironmentAsset(asset)

        let fetched = try await database.fetchEnvironmentAssets()
        let stored = fetched.first(where: { $0.id == "migration-test" })
        #expect(stored?.hdriYawOffset == 180.0)
    }

    @Test func deleteMissingAssetIsNoOpAndDeleteImportedRemovesFile() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-delete-idempotent.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true }
        )
        try await manager.deleteAsset(id: "missing")

        let source = rootDir.appendingPathComponent("delete-me.hdr")
        try Data("fake-hdr".utf8).write(to: source)
        let imported = try await manager.importEnvironment(from: source)
        #expect(FileManager.default.fileExists(atPath: imported.assetPath))

        try await manager.deleteAsset(id: imported.id)

        #expect(!FileManager.default.fileExists(atPath: imported.assetPath))
        #expect(try await manager.fetchAssets().isEmpty)
        #expect(try await manager.activeAsset() == nil)
    }

    @Test func resolvedAssetURLHandlesExistingMissingAndBundlePaths() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-resolved-url.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let envDir = rootDir.appendingPathComponent("env", isDirectory: true)
        try FileManager.default.createDirectory(at: envDir, withIntermediateDirectories: true)
        let manager = EnvironmentCatalogManager(database: database, environmentsDirectory: envDir)
        let existingFile = envDir.appendingPathComponent("existing.hdr")
        try Data("fake-hdr".utf8).write(to: existingFile)
        let directoryURL = envDir.appendingPathComponent("directory.hdr", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        let existingAsset = EnvironmentAsset(
            id: "existing",
            name: "Existing",
            sourceType: .imported,
            assetPath: existingFile.path
        )
        let missingAsset = EnvironmentAsset(
            id: "missing",
            name: "Missing",
            sourceType: .imported,
            assetPath: envDir.appendingPathComponent("missing.hdr").path
        )
        let externalAsset = EnvironmentAsset(
            id: "external",
            name: "External",
            sourceType: .imported,
            assetPath: rootDir.appendingPathComponent("outside.hdr").path
        )
        let directoryAsset = EnvironmentAsset(
            id: "directory",
            name: "Directory",
            sourceType: .imported,
            assetPath: directoryURL.path
        )
        let bundleAsset = EnvironmentAsset(
            id: "bundle",
            name: "Bundle",
            sourceType: .bundled,
            assetPath: "bundle://does/not/exist.usdz"
        )
        let emptyBundlePathAsset = EnvironmentAsset(
            id: "empty-bundle-path",
            name: "Empty Bundle Path",
            sourceType: .bundled,
            assetPath: "bundle:///"
        )

        #expect(await manager.resolvedAssetURL(for: existingAsset) == existingFile)
        #expect(await manager.resolvedAssetURL(for: missingAsset) == nil)
        #expect(await manager.resolvedAssetURL(for: externalAsset) == nil)
        #expect(await manager.resolvedAssetURL(for: directoryAsset) == nil)
        #expect(await manager.resolvedAssetURL(for: bundleAsset) == nil)
        #expect(await manager.resolvedAssetURL(for: emptyBundlePathAsset) == nil)
    }

    @Test func bootstrapPrunesImportedAssetsWhoseFilesAreMissing() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-prune-missing.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let envDir = rootDir.appendingPathComponent("env", isDirectory: true)
        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: envDir,
            assetValidator: { _ in true }
        )

        // Create a real file and import it.
        let source = rootDir.appendingPathComponent("temp.hdr")
        try Data("fake-hdr".utf8).write(to: source)
        let imported = try await manager.importEnvironment(from: source)

        // First bootstrap — asset still has its backing file.
        try await manager.bootstrapCuratedAssets()
        var assets = try await manager.fetchAssets()
        #expect(assets.contains(where: { $0.id == imported.id }), "Asset should survive bootstrap when file exists")

        // Delete the backing file, simulating app reinstall / manual deletion.
        try FileManager.default.removeItem(atPath: imported.assetPath)

        // Second bootstrap — should prune the orphan.
        try await manager.bootstrapCuratedAssets()
        assets = try await manager.fetchAssets()
        #expect(!assets.contains(where: { $0.id == imported.id }), "Orphaned imported asset should be pruned on second bootstrap")
    }

    @Test func bootstrapPrunesImportedAssetsWhosePathsAreDirectories() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-prune-directory.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let envDir = rootDir.appendingPathComponent("env", isDirectory: true)
        try FileManager.default.createDirectory(at: envDir, withIntermediateDirectories: true)
        let directoryURL = envDir.appendingPathComponent("not-a-loadable-asset.hdr", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: envDir,
            assetValidator: { _ in true }
        )
        let asset = EnvironmentAsset(
            id: "directory-asset",
            name: "Directory Asset",
            sourceType: .imported,
            assetPath: directoryURL.path,
            isActive: true
        )
        try await database.saveEnvironmentAsset(asset)

        try await manager.bootstrapCuratedAssets()
        let assets = try await manager.fetchAssets()

        #expect(!assets.contains(where: { $0.id == asset.id }))
        #expect(try await manager.activeAsset() == nil)
    }

    @Test func transientManagedFileInspectionFailurePreservesCatalogAndSelection() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-transient-inspection.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let envDir = rootDir.appendingPathComponent("env", isDirectory: true)
        try FileManager.default.createDirectory(at: envDir, withIntermediateDirectories: true)
        let assetURL = envDir.appendingPathComponent("protected.hdr", isDirectory: false)
        let thumbnailURL = envDir.appendingPathComponent("protected.thumb.png", isDirectory: false)
        let assetBytes = Data("temporarily-protected".utf8)
        let thumbnailBytes = Data("retained-thumbnail".utf8)
        try assetBytes.write(to: assetURL)
        try thumbnailBytes.write(to: thumbnailURL)
        let asset = EnvironmentAsset(
            id: "transient-inspection",
            name: "Protected Environment",
            sourceType: .imported,
            assetPath: assetURL.path,
            thumbnailPath: thumbnailURL.path,
            hdriYawOffset: 1.5,
            environmentTag: "quiet",
            isActive: true
        )
        try await database.saveEnvironmentAsset(asset)
        try await database.setSetting(key: SettingsKeys.preferredEnvironment, value: asset.id)
        let storedAsset = try #require(await database.fetchEnvironmentAssets().first(where: { $0.id == asset.id }))
        let availability = Mutex(EnvironmentManagedFileAvailability.inspectionUnavailable)

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: envDir,
            managedFileInspector: { _ in availability.withLock { $0 } }
        )

        #expect(await manager.assetAccess(for: asset) == .temporarilyUnavailable)
        #expect(await manager.resolvedAssetURL(for: asset) == nil)
        #expect(try await !manager.activateAsset(id: asset.id))
        #expect(try await manager.fetchAssets().first(where: { $0.id == asset.id }) == storedAsset)
        #expect(try await manager.activeAsset() == storedAsset)
        #expect(try await database.getSetting(key: SettingsKeys.preferredEnvironment) == asset.id)
        #expect(try Data(contentsOf: assetURL) == assetBytes)
        #expect(try Data(contentsOf: thumbnailURL) == thumbnailBytes)

        availability.withLock { $0 = .available }
        #expect(await manager.assetAccess(for: asset) == .available(assetURL.standardizedFileURL))
        #expect(try await manager.activateAsset(id: asset.id))
        #expect(try await manager.activeAsset() == storedAsset)
        #expect(try await database.getSetting(key: SettingsKeys.preferredEnvironment) == asset.id)
    }

    @Test func missingBundledResourceCannotReplaceTheCurrentSelection() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-missing-bundled.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true)
        )
        let active = EnvironmentAsset(id: "active", name: "Active", sourceType: .bundled, assetPath: "neutral", isActive: true)
        let missing = EnvironmentAsset(
            id: "missing-bundle-fixture",
            name: "Unavailable",
            sourceType: .bundled,
            assetPath: "bundle://Nonexistent-QA-Bundle-Fixture.usdz"
        )
        try await database.saveEnvironmentAsset(active)
        try await database.saveEnvironmentAsset(missing)
        try await database.setSetting(key: SettingsKeys.preferredEnvironment, value: active.id)

        #expect(await manager.assetAccess(for: missing) == .missing)
        #expect(try await !manager.activateAsset(id: missing.id))
        #expect(try await manager.activeAsset()?.id == active.id)
        #expect(try await database.getSetting(key: SettingsKeys.preferredEnvironment) == active.id)
    }

    @Test func bootstrapPrunesOnEveryCallNotJustFirstLaunch() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-prune-every-launch.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let envDir = rootDir.appendingPathComponent("env", isDirectory: true)
        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: envDir,
            assetValidator: { _ in true }
        )

        // Run bootstrap once (simulating first launch).
        try await manager.bootstrapCuratedAssets()

        // Import an asset after first bootstrap.
        let source = rootDir.appendingPathComponent("late.hdr")
        try Data("fake-hdr-late".utf8).write(to: source)
        let imported = try await manager.importEnvironment(from: source)

        // Delete the backing file.
        try FileManager.default.removeItem(atPath: imported.assetPath)

        // Run bootstrap again (simulating second launch).
        try await manager.bootstrapCuratedAssets()
        let assets = try await manager.fetchAssets()
        #expect(!assets.contains(where: { $0.id == imported.id }), "Asset imported after first bootstrap should still be pruned on subsequent bootstrap")
    }

    @Test func localImportFailsCleanlyIfSourceDisappearsDuringValidationRace() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-local-race.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let validationGate = ValidationGate()
        let envDir = rootDir.appendingPathComponent("env", isDirectory: true)
        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: envDir,
            assetValidator: { url in
                await validationGate.validate(url: url)
            }
        )

        let source = rootDir.appendingPathComponent("race.hdr")
        try Data("fake-hdr".utf8).write(to: source)

        let importTask = Task { try await manager.importEnvironment(from: source) }
        await validationGate.waitForValidationStart()

        try FileManager.default.removeItem(at: source)
        await validationGate.allowValidationToContinue()

        do {
            _ = try await importTask.value
            Issue.record("Expected import to fail after source file deletion")
        } catch {
            // Expected: copy from source should fail once file is removed.
        }

        let assets = try await manager.fetchAssets()
        #expect(assets.isEmpty)
    }

    @Test func cancelledRemoteImportDoesNotPersistAssetsOrTempFiles() async throws {
        let (database, rootDir) = try await makeDatabase(named: "environment-catalog-remote-cancel.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let fetchGate = CancellableRemoteFetchGate()
        let envDir = rootDir.appendingPathComponent("env", isDirectory: true)
        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: envDir,
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                try await fetchGate.fetch(url: url)
            }
        )

        let importTask = Task {
            try await manager.importEnvironment(fromRemote: URL(string: "https://8.8.8.8/cancel.hdr")!)
        }

        await fetchGate.waitForFetchStart()
        importTask.cancel()

        do {
            _ = try await importTask.value
            Issue.record("Expected remote import cancellation to throw")
        } catch let error as EnvironmentCatalogError {
            if case .downloadFailed = error {
                // Expected because cancellation is wrapped as a download failure.
            } else {
                Issue.record("Expected downloadFailed error, got: \(error)")
            }
        } catch {
            Issue.record("Expected EnvironmentCatalogError, got: \(error)")
        }

        let assets = try await manager.fetchAssets()
        #expect(assets.isEmpty)

        if FileManager.default.fileExists(atPath: envDir.path) {
            let files = try FileManager.default.contentsOfDirectory(atPath: envDir.path)
            #expect(files.isEmpty)
        }
    }

    private func makeDatabase(named fileName: String) async throws -> (DatabaseManager, URL) {
        let rootDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        let database = try DatabaseManager(inMemoryNamed: "\(fileName)-\(UUID().uuidString)")
        try await database.migrate()
        return (database, rootDir)
    }
}

private actor ValidationGate {
    private var validationStartedContinuation: CheckedContinuation<Void, Never>?
    private var validationContinuation: CheckedContinuation<Bool, Never>?

    func validate(url _: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            validationContinuation = continuation
            validationStartedContinuation?.resume()
            validationStartedContinuation = nil
        }
    }

    func waitForValidationStart() async {
        if validationContinuation != nil {
            return
        }

        await withCheckedContinuation { continuation in
            validationStartedContinuation = continuation
        }
    }

    func allowValidationToContinue(result: Bool = true) {
        validationContinuation?.resume(returning: result)
        validationContinuation = nil
    }
}

private actor CancellableRemoteFetchGate {
    private var fetchStartedContinuation: CheckedContinuation<Void, Never>?
    private var fetchContinuation: CheckedContinuation<(Data, URLResponse), Error>?

    func fetch(url: URL) async throws -> (Data, URLResponse) {
        try await withTaskCancellationHandler(
            operation: {
                try await withCheckedThrowingContinuation { continuation in
                    fetchContinuation = continuation
                    fetchStartedContinuation?.resume()
                    fetchStartedContinuation = nil
                }
            },
            onCancel: {
                Task { await self.resumeFetchIfNeeded(throwing: CancellationError()) }
            }
        )
    }

    func waitForFetchStart() async {
        if fetchContinuation != nil {
            return
        }

        await withCheckedContinuation { continuation in
            fetchStartedContinuation = continuation
        }
    }

    private func resumeFetchIfNeeded(throwing error: Error) {
        fetchContinuation?.resume(throwing: error)
        fetchContinuation = nil
    }
}
