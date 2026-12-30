import Foundation
import Synchronization
import Testing
@testable import VPStudio

/// Test-only adapter for the many small in-memory fixtures in this suite. The
/// production contract is file-backed; keeping fixture `Data` here prevents the
/// shipping downloader from regressing to a response-sized memory buffer.
func stagedEnvironmentRemoteFileFetcher(
    _ fetcher: @escaping @Sendable (URL) async throws -> (Data, URLResponse)
) -> EnvironmentCatalogManager.RemoteFileFetcher {
    { url, destinationURL in
        let (data, response) = try await fetcher(url)
        try data.write(to: destinationURL, options: .atomic)
        return response
    }
}

@Suite("EnvironmentCatalogManager Remote Import Tests", .serialized)
struct EnvironmentRemoteImportTests {
    // Mocked imports still run host validation; public numeric links keep them DNS-independent.

    private func makeDatabase(named fileName: String) async throws -> (DatabaseManager, URL) {
        let rootDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        let database = try DatabaseManager(inMemoryNamed: "\(fileName)-\(UUID().uuidString)")
        try await database.migrate()
        return (database, rootDir)
    }

    @Test
    func remoteStreamAccumulatorKeepsMemoryBoundedAndRejectsTheFirstOversizeByte() throws {
        var accumulator = EnvironmentRemoteStreamAccumulator(
            maximumByteCount: 8,
            flushByteCount: 3
        )
        var written = Data()
        for byte in UInt8(0)..<UInt8(8) {
            if let chunk = try accumulator.append(byte) {
                written.append(chunk)
            }
        }
        written.append(accumulator.finish())

        #expect(written == Data([0, 1, 2, 3, 4, 5, 6, 7]))
        #expect(accumulator.totalByteCount == 8)
        #expect(accumulator.maximumObservedBufferedByteCount <= 3)
        #expect(throws: (any Error).self) {
            _ = try accumulator.append(8)
        }
    }

    @Test
    func fileBackedRemoteFetcherPreservesLegitimateImportBehavior() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-file-backed-control.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { url in
                (try? Data(contentsOf: url)) == Data("HDR content".utf8)
            },
            remoteFileFetcher: { url, destinationURL in
                _ = FileManager.default.createFile(atPath: destinationURL.path, contents: nil)
                let handle = try FileHandle(forWritingTo: destinationURL)
                try handle.write(contentsOf: Data("HDR ".utf8))
                try handle.write(contentsOf: Data("content".utf8))
                try handle.close()
                return HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "image/vnd.radiance"]
                )!
            }
        )

        let asset = try await manager.importEnvironment(
            fromRemote: URL(string: "https://93.184.216.34/control.hdr")!
        )

        #expect(FileManager.default.fileExists(atPath: asset.assetPath))
        #expect(try Data(contentsOf: URL(fileURLWithPath: asset.assetPath)) == Data("HDR content".utf8))
    }

    @Test
    func sparseOversizeRemoteFileIsRejectedAndStagingIsCleaned() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-sparse-oversize.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let stagedPath = Mutex<String?>(nil)
        let environmentsDirectory = rootDir.appendingPathComponent("env", isDirectory: true)
        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: environmentsDirectory,
            assetValidator: { _ in
                Issue.record("Oversize remote file must fail before asset validation")
                return true
            },
            remoteFileFetcher: { url, destinationURL in
                stagedPath.withLock { $0 = destinationURL.path }
                _ = FileManager.default.createFile(atPath: destinationURL.path, contents: nil)
                let handle = try FileHandle(forWritingTo: destinationURL)
                try handle.truncate(
                    atOffset: UInt64(EnvironmentImportValidationPolicy.maxFileSizeBytes + 1)
                )
                try handle.close()
                return HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "image/vnd.radiance"]
                )!
            }
        )

        await #expect(throws: EnvironmentCatalogError.self) {
            _ = try await manager.importEnvironment(
                fromRemote: URL(string: "https://93.184.216.34/oversize.hdr")!
            )
        }

        let rawStagedPath = stagedPath.withLock { $0 }
        #expect(rawStagedPath.map { !FileManager.default.fileExists(atPath: $0) } == true)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: environmentsDirectory.path))?.isEmpty != false)
    }

    @Test
    func importEnvironmentFromRemoteSuccess() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-import-success.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("HDR DATA".utf8), response)
            }
        )

        let result = try await manager.importEnvironment(
            fromRemote: URL(string: "https://8.8.8.8/cinema.hdr")!
        )

        #expect(result.name == "cinema")
        #expect(result.sourceType == .imported)
        #expect(result.assetPath.hasSuffix(".hdr"))
    }

    @Test
    func importEnvironmentFromRemoteInfersExtensionlessHDRDownloadFromContentType() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-import-extensionless-hdr.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "image/vnd.radiance"]
                )!
                return (Data("HDR DATA".utf8), response)
            }
        )

        let result = try await manager.importEnvironment(
            fromRemote: URL(string: "https://8.8.8.8/download?asset=cinema")!
        )

        #expect(result.assetPath.hasSuffix(".hdr"))
        #expect(FileManager.default.fileExists(atPath: result.assetPath))
    }

    @Test
    func importEnvironmentFromRemoteUsesFinalResponseURLNameAfterRedirect() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-import-final-url-name.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { _ in
                // Use a public literal so this security-policy test is deterministic
                // even when the runner has no DNS access.
                let finalURL = URL(string: "https://93.184.216.34/redirected-cinema-hall.hdr")!
                let response = HTTPURLResponse(url: finalURL, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("HDR DATA".utf8), response)
            }
        )

        let result = try await manager.importEnvironment(
            fromRemote: URL(string: "https://93.184.216.34/download")!
        )

        #expect(result.name == "redirected-cinema-hall")
        #expect(result.assetPath.hasSuffix(".hdr"))
    }

    @Test
    func importEnvironmentFromRemoteRejectsUnsupportedContentTypeBeforeValidation() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-import-spoofed-content-type.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let validatorCallCount = Mutex(0)
        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in
                validatorCallCount.withLock { $0 += 1 }
                return true
            },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "text/plain"]
                )!
                return (Data("not an hdr".utf8), response)
            }
        )

        do {
            _ = try await manager.importEnvironment(
                fromRemote: URL(string: "https://8.8.8.8/spoofed.hdr")!
            )
            Issue.record("Expected unsupported file type for mismatched remote content type")
        } catch EnvironmentCatalogError.unsupportedFileType {
            #expect(Bool(true))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(validatorCallCount.withLock { $0 } == 0)
    }

    @Test
    func importEnvironmentFromRemoteWithPreferredName() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-import-name.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("HDR".utf8), response)
            }
        )

        let result = try await manager.importEnvironment(
            fromRemote: URL(string: "https://8.8.8.8/some-path.hdr")!,
            preferredName: "My Custom Cinema"
        )

        #expect(result.name == "My Custom Cinema")
    }

    @Test
    func importEnvironmentFromRemoteSanitizesPreferredDisplayName() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-import-sanitized-name.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("HDR".utf8), response)
            }
        )

        let result = try await manager.importEnvironment(
            fromRemote: URL(string: "https://8.8.8.8/some-path.hdr")!,
            preferredName: "  Cinema/\nHall\tHDRI:4K  "
        )

        #expect(result.name == "Cinema Hall HDRI 4K")
    }

    @Test
    func importEnvironmentFromRemoteSanitizesEncodedSourceName() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-import-encoded-source-name.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("HDR".utf8), response)
            }
        )

        let result = try await manager.importEnvironment(
            fromRemote: URL(string: "https://8.8.8.8/Cinema%2FHall%0AName.hdr")!
        )

        #expect(result.name == "Cinema Hall Name")
    }

    @Test
    func importEnvironmentFromRemoteCapsLongPreferredDisplayName() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-import-long-name.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("HDR".utf8), response)
            }
        )

        let result = try await manager.importEnvironment(
            fromRemote: URL(string: "https://8.8.8.8/very-long.hdr")!,
            preferredName: String(repeating: "A", count: 120)
        )

        #expect(result.name.count == 80)
    }

    @Test
    func importEnvironmentFromRemoteWithLicenseAndAttribution() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-import-metadata.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("HDR".utf8), response)
            }
        )

        let result = try await manager.importEnvironment(
            fromRemote: URL(string: "https://8.8.8.8/env.hdr")!,
            licenseName: "CC0 1.0 Universal",
            sourceAttributionURL: "https://polyhaven.com/a/sky"
        )

        #expect(result.licenseName == "CC0 1.0 Universal")
        #expect(result.sourceAttributionURL == "https://polyhaven.com/a/sky")
    }

    @Test
    func importEnvironmentFromRemoteSanitizesPersistedMetadata() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-import-sanitized-metadata.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("HDR".utf8), response)
            }
        )

        let result = try await manager.importEnvironment(
            fromRemote: URL(string: "https://8.8.8.8/env.hdr")!,
            licenseName: "  CC0  ",
            sourceAttributionURL: " javascript:alert(1) ",
            previewImagePath: "/etc/passwd"
        )

        #expect(result.licenseName == "CC0")
        #expect(result.sourceAttributionURL == nil)
        #expect(result.previewImagePath == nil)
    }

    @Test
    func importEnvironmentFromRemoteDropsDirectoryPreviewImagePath() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-import-directory-preview.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let envDir = rootDir.appendingPathComponent("env", isDirectory: true)
        let previewDirectory = envDir.appendingPathComponent("preview.jpg", isDirectory: true)
        try FileManager.default.createDirectory(at: previewDirectory, withIntermediateDirectories: true)

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: envDir,
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("HDR".utf8), response)
            }
        )

        let result = try await manager.importEnvironment(
            fromRemote: URL(string: "https://8.8.8.8/env.hdr")!,
            previewImagePath: previewDirectory.path
        )

        #expect(result.previewImagePath == nil)
    }

    @Test
    func importEnvironmentFromRemoteDropsInsecureAttributionURL() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-import-http-attribution.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("HDR".utf8), response)
            }
        )

        let result = try await manager.importEnvironment(
            fromRemote: URL(string: "https://8.8.8.8/env.hdr")!,
            sourceAttributionURL: "http://example.com/insecure-source"
        )

        #expect(result.sourceAttributionURL == nil)
    }

    @Test
    func importEnvironmentFromRemoteDropsAttributionURLWithSensitiveQuery() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-import-secret-attribution.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("HDR".utf8), response)
            }
        )

        for parameterName in ["apikey", "api-key", "client_secret", "clientSecret", "secret", "password", "jwt", "refreshToken", "authToken", "session", "x-amz-signature"] {
            let result = try await manager.importEnvironment(
                fromRemote: URL(string: "https://8.8.8.8/env.hdr")!,
                sourceAttributionURL: "https://example.com/source?\(parameterName)=secret"
            )

            #expect(result.sourceAttributionURL == nil)
        }
    }

    @Test
    func importEnvironmentFromRemoteHTTPError() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-http-error.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!
                return (Data(), response)
            }
        )

        do {
            _ = try await manager.importEnvironment(
                fromRemote: URL(string: "https://8.8.8.8/notfound.hdr")!
            )
            Issue.record("Expected download failed error")
        } catch EnvironmentCatalogError.downloadFailed(let reason) {
            #expect(reason.contains("404") || reason.contains("HTTP 404"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test
    func importEnvironmentFromRemoteNetworkError() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-network-error.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        struct NetworkError: LocalizedError {
            var errorDescription: String? {
                "Request failed for https://example.com/error.hdr?api-key=environment-fixture-token"
            }
        }
        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { _ in throw NetworkError() }
        )

        do {
            _ = try await manager.importEnvironment(
                fromRemote: URL(string: "https://8.8.8.8/error.hdr")!
            )
            Issue.record("Expected download failed error")
        } catch EnvironmentCatalogError.downloadFailed(let reason) {
            // Batch 53c: hidden values are left out of shown text, not shown as "REDACTED".
            #expect(!reason.contains("REDACTED"))
            #expect(!reason.contains("environment-fixture-token"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test
    func importEnvironmentFromRemoteEmptyData() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-empty-data.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data(), response)
            }
        )

        do {
            _ = try await manager.importEnvironment(
                fromRemote: URL(string: "https://8.8.8.8/empty.hdr")!
            )
            Issue.record("Expected download failed error")
        } catch EnvironmentCatalogError.downloadFailed(let reason) {
            #expect(reason.contains("No data") || reason.contains("empty"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test
    func importEnvironmentFromRemoteRejectsOversizeContentLength() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-oversize-content-length.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: [
                        "Content-Length": "\(EnvironmentImportValidationPolicy.maxFileSizeBytes + 1)"
                    ]
                )!
                return (Data("HDR".utf8), response)
            }
        )

        do {
            _ = try await manager.importEnvironment(
                fromRemote: URL(string: "https://8.8.8.8/huge.hdr")!
            )
            Issue.record("Expected unsupported file type error")
        } catch EnvironmentCatalogError.unsupportedFileType {
            #expect(Bool(true))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test
    func importEnvironmentFromRemoteRejectsNonHTTPSBeforeFetching() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-reject-non-https.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let fetchCount = Mutex(0)
        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                fetchCount.withLock { $0 += 1 }
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("HDR".utf8), response)
            }
        )

        for rawURL in [
            "http://example.com/insecure.hdr",
            "file:///tmp/local.hdr",
            "ftp://example.com/legacy.hdr"
        ] {
            do {
                _ = try await manager.importEnvironment(fromRemote: URL(string: rawURL)!)
                Issue.record("Expected HTTPS rejection for \(rawURL)")
            } catch EnvironmentCatalogError.downloadFailed(let reason) {
                #expect(reason.contains("HTTPS"))
            } catch {
                Issue.record("Unexpected error for \(rawURL): \(error)")
            }
        }

        #expect(fetchCount.withLock { $0 } == 0)
    }

    @Test
    func importEnvironmentFromRemoteRejectsCredentialURLBeforeFetching() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-reject-credentials.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let fetchCount = Mutex(0)
        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                fetchCount.withLock { $0 += 1 }
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("HDR".utf8), response)
            }
        )

        do {
            _ = try await manager.importEnvironment(
                fromRemote: URL(string: "https://user:password@example.com/secret.hdr")!
            )
            Issue.record("Expected credential URL rejection")
        } catch EnvironmentCatalogError.downloadFailed {
            #expect(Bool(true))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(fetchCount.withLock { $0 } == 0)
    }

    @Test
    func importEnvironmentFromRemoteRejectsSensitiveQueryURLBeforeFetching() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-reject-secret-query.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let fetchCount = Mutex(0)
        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                fetchCount.withLock { $0 += 1 }
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("HDR".utf8), response)
            }
        )

        for parameterName in ["token", "client_secret", "clientSecret", "secret", "password", "jwt", "refreshToken", "authToken", "sid", "x-amz-signature"] {
            do {
                _ = try await manager.importEnvironment(
                    fromRemote: URL(string: "https://example.com/secret.hdr?\(parameterName)=secret")!
                )
                Issue.record("Expected sensitive query URL rejection for \(parameterName)")
            } catch EnvironmentCatalogError.downloadFailed {
                #expect(Bool(true))
            } catch {
                Issue.record("Unexpected error for \(parameterName): \(error)")
            }
        }

        #expect(fetchCount.withLock { $0 } == 0)
    }

    @Test
    func importEnvironmentFromRemoteRejectsPrivateNetworkHostsBeforeFetching() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-reject-private-hosts.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let fetchCount = Mutex(0)
        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                fetchCount.withLock { $0 += 1 }
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("HDR".utf8), response)
            }
        )

        for rawURL in [
            "https://localhost/sky.hdr",
            "https://127.0.0.1/sky.hdr",
            "https://10.0.0.8/sky.hdr",
            "https://172.20.10.4/sky.hdr",
            "https://192.168.1.2/sky.hdr",
            "https://[::1]/sky.hdr",
            "https://[fd00::1]/sky.hdr",
            "https://preview.local/sky.hdr",
        ] {
            do {
                _ = try await manager.importEnvironment(fromRemote: URL(string: rawURL)!)
                Issue.record("Expected private host rejection for \(rawURL)")
            } catch EnvironmentCatalogError.downloadFailed {
                #expect(Bool(true))
            } catch {
                Issue.record("Unexpected error for \(rawURL): \(error)")
            }
        }

        #expect(fetchCount.withLock { $0 } == 0)
    }

    @Test
    func remoteRedirectPolicyRejectsUnsafeTargetsBeforeFollow() async throws {
        let safeTargets = [
            "https://93.184.216.34/cinema.hdr",
            "https://93.184.216.34/download?asset=cinema",
        ]
        for rawURL in safeTargets {
            let request = URLRequest(url: try #require(URL(string: rawURL)))
            #expect(EnvironmentCatalogManager.validatedRemoteRedirectRequest(request) != nil)
        }

        let unsafeTargets = [
            "http://example.com/cinema.hdr",
            "https://user:password@example.com/cinema.hdr",
            "https://example.com/cinema.hdr?access_token=secret",
            "https://127.0.0.1/cinema.hdr",
            "https://0x7f000001/cinema.hdr",
            "https://[::ffff:127.0.0.1]/cinema.hdr",
            "https://example.com/cinema.txt",
        ]
        for rawURL in unsafeTargets {
            let request = URLRequest(url: try #require(URL(string: rawURL)))
            #expect(EnvironmentCatalogManager.validatedRemoteRedirectRequest(request) == nil)
        }
    }

    @Test
    func importEnvironmentFromRemoteRejectsDowngradedFinalResponseURLBeforeValidation() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-reject-downgrade.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let fetchCount = Mutex(0)
        let validatorCallCount = Mutex(0)
        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in
                validatorCallCount.withLock { $0 += 1 }
                return true
            },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { _ in
                fetchCount.withLock { $0 += 1 }
                let downgradedURL = URL(string: "http://example.com/redirected.hdr")!
                let response = HTTPURLResponse(
                    url: downgradedURL,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )!
                return (Data("HDR".utf8), response)
            }
        )

        do {
            _ = try await manager.importEnvironment(
                fromRemote: URL(string: "https://8.8.8.8/start.hdr")!
            )
            Issue.record("Expected HTTPS downgrade rejection")
        } catch EnvironmentCatalogError.downloadFailed(let reason) {
            #expect(reason.contains("HTTPS"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(fetchCount.withLock { $0 } == 1)
        #expect(validatorCallCount.withLock { $0 } == 0)
    }

    @Test
    func importEnvironmentFromRemoteRejectsSensitiveFinalResponseURLBeforeValidation() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-reject-secret-final-url.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let fetchCount = Mutex(0)
        let validatorCallCount = Mutex(0)
        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in
                validatorCallCount.withLock { $0 += 1 }
                return true
            },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { _ in
                fetchCount.withLock { $0 += 1 }
                let finalURL = URL(string: "https://example.com/redirected.hdr?access_token=secret")!
                let response = HTTPURLResponse(
                    url: finalURL,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )!
                return (Data("HDR".utf8), response)
            }
        )

        do {
            _ = try await manager.importEnvironment(
                fromRemote: URL(string: "https://8.8.8.8/start.hdr")!
            )
            Issue.record("Expected sensitive final URL rejection")
        } catch EnvironmentCatalogError.downloadFailed {
            #expect(Bool(true))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(fetchCount.withLock { $0 } == 1)
        #expect(validatorCallCount.withLock { $0 } == 0)
    }

    @Test
    func importEnvironmentFromRemoteRejectsUnsupportedFinalResponseExtensionBeforeValidation() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-reject-unsupported-final-extension.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let fetchCount = Mutex(0)
        let validatorCallCount = Mutex(0)
        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in
                validatorCallCount.withLock { $0 += 1 }
                return true
            },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { _ in
                fetchCount.withLock { $0 += 1 }
                let finalURL = URL(string: "https://example.com/redirected.txt")!
                let response = HTTPURLResponse(
                    url: finalURL,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "image/vnd.radiance"]
                )!
                return (Data("HDR".utf8), response)
            }
        )

        do {
            _ = try await manager.importEnvironment(
                fromRemote: URL(string: "https://8.8.8.8/start")!
            )
            Issue.record("Expected unsupported final response extension rejection")
        } catch EnvironmentCatalogError.unsupportedFileType {
            #expect(Bool(true))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(fetchCount.withLock { $0 } == 1)
        #expect(validatorCallCount.withLock { $0 } == 0)
    }

    @Test
    func importEnvironmentFromRemoteWithURLProtocolHarness() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-harness.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let session = URLProtocolHarness.makeSession { request in
            #expect(request.url?.host == "8.8.8.8")
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data("HDR content".utf8))
        }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                try await session.data(for: URLRequest(url: url))
            }
        )

        let result = try await manager.importEnvironment(
            fromRemote: URL(string: "https://8.8.8.8/harness-test.hdr")!
        )

        #expect(result.assetPath.hasSuffix(".hdr"))
        #expect(FileManager.default.fileExists(atPath: result.assetPath))
    }

    @Test
    func importEnvironmentFromRemoteHTTP500() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-500.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!
                return (Data("Internal Server Error".utf8), response)
            }
        )

        do {
            _ = try await manager.importEnvironment(
                fromRemote: URL(string: "https://8.8.8.8/500.hdr")!
            )
            Issue.record("Expected download failed error")
        } catch EnvironmentCatalogError.downloadFailed(let reason) {
            #expect(reason.contains("500"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test
    func importEnvironmentFromRemoteWithHDRIYawOffsetOverride() async throws {
        let (database, rootDir) = try await makeDatabase(named: "remote-yaw-override.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("HDR".utf8), response)
            }
        )

        let result = try await manager.importEnvironment(
            fromRemote: URL(string: "https://8.8.8.8/yaw-test.hdr")!,
            hdriYawOffset: 180.0
        )

        #expect(result.hdriYawOffset == 180.0)
    }

    @Test
    func importCuratedPresetAlreadyExistsReturnsExisting() async throws {
        let (database, rootDir) = try await makeDatabase(named: "curated-exists.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let session = URLProtocolHarness.makeSession { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data("HDR".utf8))
        }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                try await session.data(for: URLRequest(url: url))
            }
        )

        let preset = CuratedEnvironmentPreset(
            id: "existing-preset",
            name: "Test Theater",
            description: "A test theater",
            provider: .polyHaven,
            downloadURL: URL(string: "https://8.8.8.8/theater.hdr")!,
            sourceAttributionURL: "https://example.com",
            licenseName: "CC0"
        )

        let first = try await manager.importCuratedPreset(preset)
        let second = try await manager.importCuratedPreset(preset)

        #expect(first.id == second.id)
    }

    @Test
    func importCuratedPresetCreatesNewIfNotExists() async throws {
        let (database, rootDir) = try await makeDatabase(named: "curated-new.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = EnvironmentCatalogManager(
            database: database,
            environmentsDirectory: rootDir.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true },
            remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("HDR".utf8), response)
            }
        )

        let preset = CuratedEnvironmentPreset(
            id: "new-preset",
            name: "New Theater",
            description: "A new theater",
            provider: .polyHaven,
            downloadURL: URL(string: "https://8.8.8.8/new.hdr")!,
            sourceAttributionURL: "https://example.com",
            licenseName: "CC0",
            defaultHdriYawOffset: 45.0
        )

        let imported = try await manager.importCuratedPreset(preset)

        #expect(imported.name == "New Theater")
        #expect(imported.hdriYawOffset == 45.0)
    }

    @Test func simultaneousPresetInstallsShareOneDownloadAndOneManagedAsset() async throws {
        let (database, root) = try await makeDatabase(named: "preset-twice")
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = PresetDownloadGate()
        let manager = presetManager(database: database, root: root, gate: gate)
        let preset = cinemaPreset()
        let first = Task { try await manager.importCuratedPreset(preset) }
        await gate.waitForCount(1)
        let second = Task { try await manager.importCuratedPreset(preset) }
        try? await Task.sleep(for: .milliseconds(220))
        await gate.release()

        let left = try await first.value, right = try await second.value
        #expect(await gate.count == 1)
        #expect(left.id == right.id)
        #expect(try await database.fetchEnvironmentAssets().map(\.id) == [left.id])
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("env").path).count == 1)
        #expect(try Data(contentsOf: URL(fileURLWithPath: left.assetPath)) == Data("HDR asset".utf8))
    }

    @Test func leavingOnePresetViewDoesNotCancelTheOtherInstall() async throws {
        let (database, root) = try await makeDatabase(named: "preset-one-cancel")
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = PresetDownloadGate()
        let manager = presetManager(database: database, root: root, gate: gate)
        let preset = cinemaPreset()
        let cancelled = Task { try await manager.importCuratedPreset(preset) }
        await gate.waitForCount(1)
        let remaining = Task { try await manager.importCuratedPreset(preset) }
        try? await Task.sleep(for: .milliseconds(220))
        cancelled.cancel()
        await gate.release()

        await #expect(throws: CancellationError.self) { _ = try await cancelled.value }
        let saved = try await remaining.value
        #expect(await gate.count == 1)
        #expect(try await database.fetchEnvironmentAssets().map(\.id) == [saved.id])
    }

    @Test func cancelledPresetDrainsBeforeRetryAndDoesNotCommitItsLateReply() async throws {
        let (database, root) = try await makeDatabase(named: "preset-drain")
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = PresetDownloadGate()
        let manager = presetManager(database: database, root: root, gate: gate)
        let preset = cinemaPreset()
        let cancelled = Task { try await manager.importCuratedPreset(preset) }
        await gate.waitForCount(1)
        cancelled.cancel()
        // Wait for the viewer to leave, independently of a URL transport
        // that hasn't unwound. Do not release its eventual reply yet.
        let cancelledResult = Mutex(false)
        let observer = Task {
            if case .failure(let error) = await cancelled.result, error is CancellationError {
                cancelledResult.withLock { $0 = true }
            }
        }
        let deadline = ContinuousClock.now + .seconds(1)
        while !cancelledResult.withLock({ $0 }), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(cancelledResult.withLock { $0 })

        let retry = Task { try await manager.importCuratedPreset(preset) }
        try? await Task.sleep(for: .milliseconds(160))
        #expect(await gate.count == 1)
        #expect(try await database.fetchEnvironmentAssets().isEmpty)
        await gate.release()
        await observer.value
        let saved = try await retry.value
        #expect(await gate.count == 2)
        #expect(try await database.fetchEnvironmentAssets().map(\.id) == [saved.id])
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("env").path).count == 1)
    }

    private func cinemaPreset() -> CuratedEnvironmentPreset {
        .init(id: "shared-preset", name: "Test Cinema", description: "Fixture", provider: .polyHaven,
              downloadURL: URL(string: "https://8.8.8.8/theater.hdr")!,
              sourceAttributionURL: "https://example.com/theater", licenseName: "CC0", defaultHdriYawOffset: 15)
    }

    private func presetManager(database: DatabaseManager, root: URL, gate: PresetDownloadGate) -> EnvironmentCatalogManager {
        EnvironmentCatalogManager(database: database, environmentsDirectory: root.appendingPathComponent("env", isDirectory: true),
            assetValidator: { _ in true }, remoteFileFetcher: stagedEnvironmentRemoteFileFetcher { url in
                await gate.hold()
                // Simulate a late successful reply despite cancellation;
                // the catalog's own cancellation check must stop its commit.
                return (Data("HDR asset".utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            })
    }
}

private actor PresetDownloadGate {
    private(set) var count = 0
    private var releases: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false

    func hold() async {
        count += 1
        if !isOpen { await withCheckedContinuation { releases.append($0) } }
    }

    func waitForCount(_ expected: Int) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while count < expected, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(count == expected)
    }

    func release() {
        isOpen = true
        for release in releases { release.resume() }
        releases.removeAll()
    }
}
