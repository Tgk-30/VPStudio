import Foundation
import Testing
@testable import VPStudio

/// VPSTUDIO_QA_LOOPBACK_ONLY keeps a QA launch on this Mac's own services. It
/// only adds refusals: what a mode refuses stays refused.
@Suite("QA loopback-only network gate")
struct QALoopbackOnlyGateTests {
    private let publicHosts: [NetworkCategory: String] = [
        .metadata: "api.themoviedb.org", .artwork: "image.tmdb.org", .subtitles: "api.opensubtitles.com",
        .indexers: "apibay.org", .debrid: "api.real-debrid.com", .ai: "api.anthropic.com",
        .sync: "api.trakt.tv", .environments: "cdn.example.com", .streaming: "media.example.com",
        .yawfServer: "yawf.example.com",
    ]

    @Test func loopbackPassesAndEveryPublicHostIsRefused() {
        for category in NetworkCategory.allCases {
            #expect(NetworkModeGate.refuses(category, mode: .standard, host: publicHosts[category], loopbackOnly: true),
                    "\(category)")
            for local in ["127.0.0.1", "localhost", "::1"] {
                #expect(!NetworkModeGate.refuses(category, mode: .standard, host: local, loopbackOnly: true), "\(category) \(local)")
            }
        }
    }

    @Test func withoutTheFlagNothingChanges() {
        for category in NetworkCategory.allCases {
            #expect(!NetworkModeGate.refuses(category, mode: .standard, host: publicHosts[category], loopbackOnly: false))
            for mode in NetworkMode.allCases {
                for host in [publicHosts[category], "127.0.0.1", "192.168.1.20"] {
                    #expect(NetworkModeGate.refuses(category, mode: mode, host: host, loopbackOnly: false)
                        == !NetworkModePolicy.allows(category, mode: mode, host: host))
                }
            }
        }
    }

    @Test func theFlagOnlyAddsRefusals() {
        for category in NetworkCategory.allCases {
            for mode in NetworkMode.allCases {
                for host in [publicHosts[category], "127.0.0.1", "192.168.1.20", nil] {
                    if NetworkModeGate.refuses(category, mode: mode, host: host, loopbackOnly: false) {
                        #expect(NetworkModeGate.refuses(category, mode: mode, host: host, loopbackOnly: true),
                                "\(category) \(mode) \(String(describing: host))")
                    }
                }
            }
        }
    }

    /// VPSTUDIO_QA_LIVE_CATALOG: a start-to-finish session browses the real
    /// catalogue while every other kind of connection stays on this Mac.
    @Test func theLiveCatalogueReachesItsHostsAndNothingElseDoes() {
        for category in NetworkCategory.allCases {
            let refused = NetworkModeGate.refuses(category, mode: .standard, host: publicHosts[category],
                                                  loopbackOnly: true, liveCatalog: true)
            #expect(refused == !(category == .metadata || category == .artwork), "\(category)")
            // A mode's own refusal stands, and without the loopback flag the option does nothing.
            for mode in NetworkMode.allCases {
                for host in [publicHosts[category], "127.0.0.1", nil] {
                    if NetworkModeGate.refuses(category, mode: mode, host: host, loopbackOnly: false) {
                        #expect(NetworkModeGate.refuses(category, mode: mode, host: host, loopbackOnly: true, liveCatalog: true),
                                "\(category) \(mode) \(String(describing: host))")
                    }
                    #expect(NetworkModeGate.refuses(category, mode: mode, host: host, loopbackOnly: false, liveCatalog: true)
                        == NetworkModeGate.refuses(category, mode: mode, host: host, loopbackOnly: false))
                }
            }
        }
    }

    /// QA launches hold back the title page's automatic source search and its
    /// opening action; VPSTUDIO_QA_REAL_FLOW keeps them, as in ordinary use.
    @Test func aRealFlowLaunchKeepsTheTitlePagesOwnActions() {
        typealias Snapshot = QARuntimeOptions.EnvironmentSnapshot
        #expect(!QARuntimeOptions.holdsTitlePageActions(in: Snapshot(["HOME": "/"])))
        #expect(QARuntimeOptions.holdsTitlePageActions(in: Snapshot(["VPSTUDIO_QA_LOOPBACK_ONLY": "1"])))
        #expect(QARuntimeOptions.holdsTitlePageActions(in: Snapshot(["VPSTUDIO_QA_REAL_FLOW": "0"])))
        #expect(!QARuntimeOptions.holdsTitlePageActions(in: Snapshot(["VPSTUDIO_QA_LOOPBACK_ONLY": "1", "VPSTUDIO_QA_REAL_FLOW": "1"])))
        #expect(!QARuntimeOptions.holdsTitlePageActions(in: Snapshot(["SIMCTL_CHILD_VPSTUDIO_QA_REAL_FLOW": "1"])))
    }
}
