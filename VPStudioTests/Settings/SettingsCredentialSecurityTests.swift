import Foundation
import Testing
@testable import VPStudio

private enum SettingsCredentialSecurityTestError: Error {
    case injectedBundleWriteFailure
}

private actor SettingsCredentialSecuritySecretStore: SecretStore {
    private var values: [String: String] = [:]
    private var setCounts: [String: Int] = [:]
    private var shouldFailNextBundleWrite = false

    func setSecret(_ secret: String, for key: String) async throws {
        setCounts[key, default: 0] += 1
        if key == TraktTokenPairStoragePolicy.secretKey, shouldFailNextBundleWrite {
            shouldFailNextBundleWrite = false
            throw SettingsCredentialSecurityTestError.injectedBundleWriteFailure
        }
        values[key] = secret
    }

    func getSecret(for key: String) async throws -> String? {
        values[key]
    }

    func deleteSecret(for key: String) async throws {
        values[key] = nil
    }

    func deleteAllSecrets() async throws {
        values.removeAll(keepingCapacity: false)
    }

    func failNextBundleWrite() {
        shouldFailNextBundleWrite = true
    }

    func setCount(for key: String) -> Int {
        setCounts[key, default: 0]
    }
}

private actor SettingsCredentialSecurityProbeLatch {
    private var started = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    func suspendIgnoringCancellation() async {
        started = true
        let waiters = startWaiters
        startWaiters.removeAll(keepingCapacity: false)
        for waiter in waiters {
            waiter.resume()
        }
        await withCheckedContinuation { continuation in
            releaseContinuation = continuation
        }
    }

    func waitUntilStarted() async {
        guard !started else { return }
        await withCheckedContinuation { continuation in
            startWaiters.append(continuation)
        }
    }

    func release() {
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}

@Suite("Settings credential security", .serialized)
struct SettingsCredentialSecurityTests {
    private func makeSettingsManager() async throws -> (
        manager: SettingsManager,
        database: DatabaseManager,
        secretStore: SettingsCredentialSecuritySecretStore
    ) {
        let database = try DatabaseManager(
            inMemoryNamed: "settings-credential-security-\(UUID().uuidString)"
        )
        try await database.migrate()
        let secretStore = SettingsCredentialSecuritySecretStore()
        return (
            SettingsManager(database: database, secretStore: secretStore),
            database,
            secretStore
        )
    }

    @Test
    func traktTokensPersistAsOneAuthoritativeBundle() async throws {
        let fixture = try await makeSettingsManager()

        try await fixture.manager.setTraktTokenPair(
            accessToken: "account-b-access",
            refreshToken: "account-b-refresh"
        )

        #expect(
            try await fixture.manager.getTraktTokenPair()
                == TraktTokenPair(
                    accessToken: "account-b-access",
                    refreshToken: "account-b-refresh"
                )
        )
        #expect(
            await fixture.secretStore.setCount(for: TraktTokenPairStoragePolicy.secretKey) == 1
        )
        #expect(
            try await fixture.secretStore.getSecret(
                for: SecretKey.setting(SettingsKeys.traktAccessToken)
            ) == nil
        )
        #expect(
            try await fixture.secretStore.getSecret(
                for: SecretKey.setting(SettingsKeys.traktRefreshToken)
            ) == nil
        )
        #expect(try await fixture.database.getSetting(key: SettingsKeys.traktAccessToken) == nil)
        #expect(try await fixture.database.getSetting(key: SettingsKeys.traktRefreshToken) == nil)
    }

    @Test
    func failedBundleUpdateLeavesPreviousCompletePairIntact() async throws {
        let fixture = try await makeSettingsManager()
        try await fixture.manager.setTraktTokenPair(
            accessToken: "account-a-access",
            refreshToken: "account-a-refresh"
        )
        await fixture.secretStore.failNextBundleWrite()

        do {
            try await fixture.manager.setTraktTokenPair(
                accessToken: "account-b-access",
                refreshToken: "account-b-refresh"
            )
            Issue.record("Expected the injected bundle write failure")
        } catch SettingsCredentialSecurityTestError.injectedBundleWriteFailure {
            // Expected.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(
            try await fixture.manager.getTraktTokenPair()
                == TraktTokenPair(
                    accessToken: "account-a-access",
                    refreshToken: "account-a-refresh"
                )
        )
    }

    @Test
    func interruptedLegacyTwoCallUpdateCannotMixAccounts() async throws {
        let fixture = try await makeSettingsManager()
        try await fixture.manager.setTraktTokenPair(
            accessToken: "account-a-access",
            refreshToken: "account-a-refresh"
        )

        // Simulate process termination after an older caller's first write.
        try await fixture.manager.setString(
            key: SettingsKeys.traktAccessToken,
            value: "account-b-access"
        )

        #expect(
            try await fixture.manager.getTraktTokenPair()
                == TraktTokenPair(
                    accessToken: "account-b-access",
                    refreshToken: nil
                )
        )

        await #expect(throws: SettingsManagerError.traktTokenPairRequiresAtomicUpdate) {
            try await fixture.manager.setString(
                key: SettingsKeys.traktRefreshToken,
                value: "account-b-refresh"
            )
        }
        try await fixture.manager.setTraktTokenPair(
            accessToken: "account-b-access",
            refreshToken: "account-b-refresh"
        )
        #expect(
            try await fixture.manager.getTraktTokenPair()
                == TraktTokenPair(
                    accessToken: "account-b-access",
                    refreshToken: "account-b-refresh"
                )
        )
    }

    @Test
    func refreshTokenWithoutAccessAuthorityIsRejected() async throws {
        let fixture = try await makeSettingsManager()
        try await fixture.manager.setTraktTokenPair(accessToken: nil, refreshToken: nil)

        await #expect(throws: SettingsManagerError.traktTokenPairRequiresAtomicUpdate) {
            try await fixture.manager.setString(
                key: SettingsKeys.traktRefreshToken,
                value: "orphan-refresh"
            )
        }
        await #expect(throws: SettingsManagerError.traktRefreshTokenRequiresAccessToken) {
            try await fixture.manager.setTraktTokenPair(
                accessToken: nil,
                refreshToken: "orphan-refresh"
            )
        }
        #expect(
            try await fixture.manager.getTraktTokenPair()
                == TraktTokenPair(accessToken: nil, refreshToken: nil)
        )
    }

    @Test
    func legacyPairMigratesOnceAndLegacyRowsAreRemoved() async throws {
        let fixture = try await makeSettingsManager()
        try await fixture.database.setSetting(
            key: SettingsKeys.traktAccessToken,
            value: "legacy-access"
        )
        try await fixture.database.setSetting(
            key: SettingsKeys.traktRefreshToken,
            value: "legacy-refresh"
        )

        #expect(
            try await fixture.manager.getTraktTokenPair()
                == TraktTokenPair(
                    accessToken: "legacy-access",
                    refreshToken: "legacy-refresh"
                )
        )
        #expect(
            try await fixture.secretStore.getSecret(
                for: TraktTokenPairStoragePolicy.secretKey
            ) != nil
        )
        #expect(try await fixture.database.getSetting(key: SettingsKeys.traktAccessToken) == nil)
        #expect(try await fixture.database.getSetting(key: SettingsKeys.traktRefreshToken) == nil)
    }

    @Test
    func orphanedLegacyRefreshAuthorityIsQuarantined() async throws {
        let fixture = try await makeSettingsManager()
        try await fixture.database.setSetting(
            key: SettingsKeys.traktRefreshToken,
            value: "orphaned-legacy-refresh"
        )

        #expect(
            try await fixture.manager.getTraktTokenPair()
                == TraktTokenPair(accessToken: nil, refreshToken: nil)
        )
        #expect(try await fixture.database.getSetting(key: SettingsKeys.traktRefreshToken) == nil)
        let encoded = try #require(
            try await fixture.secretStore.getSecret(
                for: TraktTokenPairStoragePolicy.secretKey
            )
        )
        #expect(encoded.contains("orphaned-legacy-refresh") == false)
    }

    @Test
    func corruptBundleFailsClosedInsteadOfFallingBackToLegacyTokens() async throws {
        let fixture = try await makeSettingsManager()
        try await fixture.secretStore.setSecret(
            "not-json",
            for: TraktTokenPairStoragePolicy.secretKey
        )
        try await fixture.database.setSetting(
            key: SettingsKeys.traktAccessToken,
            value: "stale-access"
        )
        try await fixture.database.setSetting(
            key: SettingsKeys.traktRefreshToken,
            value: "stale-refresh"
        )

        await #expect(throws: SettingsManagerError.invalidTraktTokenBundle) {
            _ = try await fixture.manager.getTraktTokenPair()
        }
    }

    @Test @MainActor
    func canceledMetadataValidationNeverStartsSecondProvider() async {
        let latch = SettingsCredentialSecurityProbeLatch()
        var tmdbProbeCount = 0
        let configuration = MetadataProviderConfiguration(
            omdbApiKey: "omdb-secret",
            tmdbApiKey: "tmdb-secret"
        )

        let validationTask = Task { @MainActor in
            await MetadataCredentialValidationRunner.validate(
                configuration: configuration,
                shouldContinue: { true },
                omdbProbe: { _, _ in
                    await latch.suspendIgnoringCancellation()
                },
                tmdbProbe: { _, _ in
                    tmdbProbeCount += 1
                }
            )
        }

        await latch.waitUntilStarted()
        validationTask.cancel()
        await latch.release()

        let outcome = await validationTask.value
        #expect(outcome == nil)
        #expect(tmdbProbeCount == 0)
    }

    @Test @MainActor
    func metadataValidationPreservesBothLegitimateProviderProbes() async {
        var probes: [String] = []
        let outcome = await MetadataCredentialValidationRunner.validate(
            configuration: MetadataProviderConfiguration(
                omdbApiKey: "omdb-secret",
                tmdbApiKey: "tmdb-secret"
            ),
            shouldContinue: { true },
            omdbProbe: { _, _ in probes.append("OMDb") },
            tmdbProbe: { _, _ in probes.append("TMDb") }
        )

        #expect(probes == ["OMDb", "TMDb"])
        // Provider names as the settings page shows them (MetadataCredentialValidationRunner).
        #expect(outcome?.validProviders == ["OMDb", "TMDB"])
        #expect(outcome?.failedProviders.isEmpty == true)
    }

    @Test @MainActor
    func canceledInitialTraktRequestCannotProduceLaunchableFlow() async {
        let latch = SettingsCredentialSecurityProbeLatch()
        let flowTask = Task { @MainActor in
            try? await TraktDeviceCodeFlowRunner.requestTrustedDeviceCode(
                shouldContinue: { true },
                request: {
                    await latch.suspendIgnoringCancellation()
                    return DeviceCodeResponse(
                        deviceCode: "device",
                        userCode: "CODE",
                        verificationUrl: "https://trakt.tv/activate",
                        expiresIn: 600,
                        interval: 5
                    )
                }
            )
        }

        await latch.waitUntilStarted()
        flowTask.cancel()
        await latch.release()

        #expect(await flowTask.value == nil)
    }

    @Test
    func traktVerificationURLPolicyAcceptsOnlyCanonicalHTTPSActivationPage() {
        #expect(
            TraktVerificationURLPolicy.trustedURL(
                from: "https://trakt.tv/activate"
            ) == TraktVerificationURLPolicy.activationURL
        )
        #expect(
            TraktVerificationURLPolicy.trustedURL(
                from: " HTTPS://TRAKT.TV/activate/ "
            ) == TraktVerificationURLPolicy.activationURL
        )

        let untrusted = [
            "evilapp://activate",
            "file:///tmp/activate",
            "http://trakt.tv/activate",
            "https://attacker.example/activate",
            "https://trakt.tv.attacker.example/activate",
            "https://trakt.tv@attacker.example/activate",
            "https://trakt.tv:444/activate",
            "https://trakt.tv/activate?next=https://attacker.example",
            "https://trakt.tv/activate#attacker",
            "https://trakt.tv/oauth/activate",
        ]
        for value in untrusted {
            #expect(
                TraktVerificationURLPolicy.trustedURL(from: value) == nil,
                "Unexpectedly trusted \(value)"
            )
        }
    }

    @Test
    func deviceCodeServiceRejectsUntrustedRemoteVerificationURL() async {
        let session = URLProtocolHarness.makeSession { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            let body = #"{"device_code":"device","user_code":"CODE","verification_url":"evilapp://capture","expires_in":600,"interval":5}"#
            return (response, Data(body.utf8))
        }
        let service = TraktSyncService(
            clientId: "client",
            clientSecret: "secret",
            session: session
        )

        do {
            _ = try await service.requestDeviceCode()
            Issue.record("Expected an untrusted verification URL failure")
        } catch TraktError.untrustedVerificationURL {
            // Expected.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

}
