import Foundation
import Testing
@testable import VPStudio

/// What is refused before anything is sent.
@Suite("Unprotected servers outside the viewer's own network", .serialized)
struct UnprotectedSourceTests {
    /// Offline mode stands in for the network here: without the question it is
    /// the next thing to stop this address, so nothing can leave either way.
    @Test func plainFTPOutsideTheOwnNetworkAsksFirst() async throws {
        let saved = NetworkModeState.shared.mode
        defer { NetworkModeState.shared.mode = saved }
        NetworkModeState.shared.mode = .offline
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let store = MediaSourceStore(database: database, secrets: TestSecretStore())
        var sentence = ""
        do {
            _ = try await SourceBrowser(store: store).connect(kind: .ftp, name: "", address: "ftp://files.example.invalid/films",
                                                              account: nil, replacing: nil)
        } catch { sentence = SourceIssue.from(error).errorDescription ?? "" }
        #expect(sentence.contains("ftps://"), "\(sentence)")
        #expect(try await store.all().isEmpty)
    }

    @Test func plainFTPOutsideTheOwnNetworkNeedsTheViewersWord() async throws {
        #expect(SourceServerForm.needsConsent(" ftp://files.example.com/films "))
        for address in ["ftps://files.example.com", "ftp://192.168.1.20", "ftp://nas.lan", "ftp://nas.local", "", "ftp://"] {
            #expect(!SourceServerForm.needsConsent(address), "\(address)")
        }
        #expect(SourceServerForm.ftpFooter.contains("your password") && SourceServerForm.ftpFooter.contains("unprotected"))

        // Agreed: the question is not asked again. Offline mode then stops it, so nothing is sent.
        let saved = NetworkModeState.shared.mode
        defer { NetworkModeState.shared.mode = saved }
        NetworkModeState.shared.mode = .offline
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let browser = SourceBrowser(store: MediaSourceStore(database: database, secrets: TestSecretStore()))
        await #expect(throws: SourceIssue.offline) {
            _ = try await browser.connect(kind: .ftp, name: "", address: "ftp://files.example.invalid/films",
                                          account: nil, replacing: nil, acceptsUnprotected: true)
        }
    }
}
