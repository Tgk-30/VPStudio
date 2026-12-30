import Foundation
import Testing
@testable import VPStudio

/// A YAWF server release that says "3D" without a layout carries that claim
/// into the player, on the server's "next" and on history resume, as it does
/// from the title page. The ready file's own name ("… S04E08.mp4") says nothing.
@Suite("YAWF server 3D claim")
struct YAWFThreeDClaimTests {
    @Test(arguments: [false, true])
    func serverNextCarriesTheChosenReleasesThreeDClaim(threeD: Bool) async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        fixture.seedNext("same-season")
        if threeD { fixture.useReadyVersions("three-d") }
        let completion = try await fixture.finishedSeries(using: client)
        guard case .sources(let offer) = try await client.serverTitleNext(after: completion) else {
            Issue.record("Expected one ready successor"); return
        }
        let source = try #require(offer.choices.first)
        #expect(source.title.contains("3D") == threeD, "\(source.title)")
        let request = try await client.resolveServerTitleNext(source, offer: offer)
        #expect(request.stream.releaseClaims3D == threeD, "\(source.title) → \(request.stream.fileName)")
    }

    @Test(arguments: [false, true])
    func historyResumeCarriesTheChosenReleasesThreeDClaim(threeD: Bool) async throws {
        let fixture = WatchlistFixture()
        let client = try await fixture.client()
        if threeD { fixture.useReadyVersions("three-d") }
        fixture.setHistory([
            WatchlistFixture.checkpoint("tmdb-88", episode: "88-s4e7", seconds: 490, minute: 20),
            WatchlistFixture.checkpoint("tt8088888", episode: "88-s4e7", seconds: 810, minute: 22)
        ])
        guard case .saved(let selection) = try await client.serverTitleResume(WatchlistFixture.resumeSeries) else {
            Issue.record("Expected the saved episode"); return
        }
        let sources = try await client.historyResumeSources(scoped: selection)
        let source = try #require(sources.choices.first)
        #expect(source.title.contains("3D") == threeD, "\(source.title)")
        let request = try await client.resolveHistoryResume(source, selection: sources)
        #expect(request.stream.releaseClaims3D == threeD, "\(source.title) → \(request.stream.fileName)")
    }
}
