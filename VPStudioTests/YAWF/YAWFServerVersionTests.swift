import Foundation
import Testing
@testable import VPStudio

@Suite("YAWF server version and updater status")
struct YAWFServerVersionTests {
    private func health(_ extra: String) throws -> YAWFServerHealth {
        let json = """
        {"ok":true,"serverTime":"2026-12-18T10:00:00.000Z","setupRequired":false,
         "counts":{"users":1,"profiles":2,"activeSessions":1,"activeStreamSessions":0,"credentials":0,"activeInvites":0,"auditEvents":3,"recentStreamErrors":0},
         "config":{"cookieSecure":false,"cookieSameSite":"lax","trustProxy":false,"corsConfigured":false,"rawStreamUrlsEnabled":true,"webDistConfigured":true,"sessionTtlSeconds":2592000},
         "warnings":[]\(extra)}
        """
        return try JSONDecoder().decode(YAWFServerHealth.self, from: Data(json.utf8))
    }

    @Test func describesReleaseAndUpdaterStates() throws {
        let available = try health(#",             "update":{"currentVersion":"2.3.103","latestVersion":"2.4.0","available":true,"url":"https://x","state":"available","checkedAt":"2026-12-18T10:00:00.000Z"},             "updater":{"supported":true,"installType":"docker-compose","enabled":true,"state":"deferred","currentVersion":"2.3.103","candidateVersion":"2.4.0","lastCheckedAt":null,"lastChangedAt":null,"detail":"Active playback is in progress; the update was deferred."}"#)
        #expect(available.versionSummary == "Server 2.3.103 · Version 2.4.0 is available")
        #expect(available.updaterSummary == "Automatic updates on. Active playback is in progress; the update was deferred.")

        let current = try health(#","update":{"currentVersion":"2.3.103","latestVersion":"2.3.103","available":false,"url":"https://x","state":"current","checkedAt":null}"#)
        #expect(current.versionSummary == "Server 2.3.103 · Up to date")
        #expect(current.updaterSummary == nil)

        let off = try health(#",             "update":{"currentVersion":"2.3.103","latestVersion":null,"available":false,"url":"https://x","state":"disabled","checkedAt":null},             "updater":{"supported":false,"installType":"unsupported","enabled":false,"state":"unregistered","currentVersion":null,"candidateVersion":null,"lastCheckedAt":null,"lastChangedAt":null,"detail":"Automatic server installation is unavailable on this host."}"#)
        #expect(off.versionSummary == "Server 2.3.103 · Release checks are off on this server")
        #expect(off.updaterSummary == nil)
    }

    /// Coverage map S09: a failed or unknown release check says so instead of claiming the
    /// server is current, an announced release with no usable version is not offered, and the
    /// updater line says when automatic updates are off and drops an empty or overlong sentence.
    @Test func aFailedCheckAndAnOffOrUnreadableUpdaterAreToldApart() throws {
        let failed = try health(#",             "update":{"currentVersion":"2.3.103","latestVersion":null,"available":false,"url":"https://x","state":"error","checkedAt":null}"#)
        #expect(failed.versionSummary == "Server 2.3.103 · Couldn’t check for a newer release")
        let noVersion = try health(#",             "update":{"currentVersion":"2.3.103","latestVersion":"soon","available":true,"url":"https://x","state":"available","checkedAt":null}"#)
        #expect(noVersion.versionSummary == "Server 2.3.103 · Couldn’t check for a newer release")

        func updater(enabled: Bool, detail: String) throws -> YAWFServerHealth {
            try health(#",             "update":{"currentVersion":"2.3.103","latestVersion":"2.3.103","available":false,"url":"https://x","state":"current","checkedAt":null},             "updater":{"supported":true,"installType":"docker-compose","enabled":"# + (enabled ? "true" : "false")
                + #","state":"idle","currentVersion":"2.3.103","candidateVersion":null,"lastCheckedAt":null,"lastChangedAt":null,"detail":""# + detail + #""}"#)
        }
        #expect(try updater(enabled: false, detail: "Updates are paused by the owner.").updaterSummary
                == "Automatic updates off. Updates are paused by the owner.")
        #expect(try updater(enabled: true, detail: "   ").updaterSummary == nil)
        #expect(try updater(enabled: true, detail: String(repeating: "a", count: 201)).updaterSummary == nil)
        #expect(try updater(enabled: true, detail: String(repeating: "a", count: 200)).updaterSummary != nil)
    }

    @Test func olderOrMalformedServersStillDecode() throws {
        #expect(try health("").versionSummary == nil)
        let odd = try health(#","update":{"currentVersion":"next","available":"yes"},"updater":42"#)
        #expect(odd.update == nil && odd.updater == nil && odd.versionSummary == nil)
    }
}
