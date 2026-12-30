import Foundation
import Testing
@testable import VPStudio

@Suite("One-shot Detail playback request")
@MainActor
struct DetailPlaybackLaunchRequestTests {
    @Test(arguments: [DetailInitialAction.playBestCached, .resumePlayback])
    func reconstructedDetailCannotReplayTheOriginalTap(action: DetailInitialAction) throws {
        let browser = try #require(DetailPlaybackLaunchRequest(action: action))
        var launchCount = 0
        func renderDetail(_ request: DetailPlaybackLaunchRequest) {
            if request.claim(isCurrent: { request === browser }) { launchCount += 1 }
        }

        renderDetail(browser)
        renderDetail(browser)
        renderDetail(browser)

        #expect(launchCount == 1)
    }

    @Test func anotherExplicitTapOnTheSameTitleGetsItsOwnRequest() throws {
        let first = try #require(DetailPlaybackLaunchRequest(action: .playBestCached))
        let next = try #require(DetailPlaybackLaunchRequest(action: .playBestCached))
        #expect(first != next && first.id != next.id)
        #expect(first.claim(isCurrent: { true }))
        #expect(!first.claim(isCurrent: { true }))
        #expect(next.claim(isCurrent: { true }))
    }

    @Test func unrelatedRouteCannotSpendTheCurrentRequest() throws {
        let current = try #require(DetailPlaybackLaunchRequest(action: .resumePlayback))
        #expect(!current.claim(isCurrent: { false }))
        #expect(current.claim(isCurrent: { true }))
    }

    @Test func cancellationBeforeTheClaimDoesNotConsumeTheTap() async throws {
        let request = try #require(DetailPlaybackLaunchRequest(action: .playBestCached))
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return request.claim(isCurrent: { true })
        }.value
        #expect(!cancelled)
        #expect(request.claim(isCurrent: { true }))
    }

    @Test func browsingAndEpisodeSourcePickerDoNotCreateAutoplayRequests() {
        #expect(DetailPlaybackLaunchRequest(action: .none) == nil)
        #expect(DetailPlaybackLaunchRequest(action: .chooseSources) == nil)
    }

    @Test func productionWiringUsesThePersistedRequestAndChecksLateHandoffs() throws {
        let detail = try source("VPStudio/Views/Windows/Detail/DetailView.swift")
        let app = try source("VPStudio/App/AppState.swift")
        let host = try source("VPStudio/Views/Windows/Detail/BrowserDetailHost.swift")
        #expect(host.contains("isLeaf(in: context, entryID) && ownsPlaybackRequest($0)"))
        #expect(app.contains("searchDetailPlaybackRequest = DetailPlaybackLaunchRequest(action: initialAction)"))
        let begin = try #require(detail.range(of: "private func beginInitialPlayback"))
        let claim = try #require(detail.range(of: "initialPlaybackRequest.claim(isCurrent:"))
        #expect(claim.lowerBound < begin.lowerBound)
        #expect(detail.contains("guard vm.mediaItem != nil else { return }\n            hasHandledInitialAction = true\n            guard let initialPlaybackRequest"))
        let best = try #require(detail.range(of: "private func beginBestCachedPlayback", range: begin.upperBound..<detail.endIndex))
        let resumeBody = detail[begin.upperBound..<best.lowerBound]
        #expect(resumeBody.contains("func ownsResume() -> Bool { canContinueInitialPlayback() && vm.primaryPlaybackIdentity == identity }"))
        #expect(resumeBody.contains("let source = await vm.resolvePrimaryPlaybackSource(isExplicitResume: true, historyCommitFence: fence)\n        guard ownsResume()"))
        #expect(resumeBody.components(separatedBy: "canOpen: ownsResume").count - 1 == 3)
        #expect(detail[best.upperBound...].contains("let source = await vm.resolvePrimaryPlaybackSource()\n        guard canContinueInitialPlayback()"))
        #expect(detail.contains("await PreferredExternalPlaybackHandoff.attempt("))
        #expect(detail.contains("ownsLaunch: { ownsRequest() && appState.activePlayerSession == nil }"))
        #expect(detail.contains("guard !rejectedPlayNext, !rejectedExternalSourceLimits, !Task.isCancelled, ownsRequest() else { return }"))
        #expect(detail.contains("guard !Task.isCancelled, ownsRequest(), appState.activePlayerSession == nil, hasCurrentDiscoverSuccessor() else { return }"))
    }

    private func source(_ relative: String) throws -> String {
        let root = TestSourceTree.url(#filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8)
    }
}
