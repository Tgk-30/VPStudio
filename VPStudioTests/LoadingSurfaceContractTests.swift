import Foundation
import Testing
@testable import VPStudio

@Suite("Loading Surface Policies")
struct LoadingSurfacePolicyTests {
    @Test
    func libraryLoadingPolicyTracksSelectionReloads() {
        #expect(LibraryLoadingSurfacePolicy.shouldShowLoadingSurface(isLoadingSelection: true))
        #expect(LibraryLoadingSurfacePolicy.shouldShowLoadingSurface(isLoadingSelection: false) == false)
        #expect(LibraryLoadingSurfacePolicy.title == "Loading Library")
        #expect(LibraryLoadingSurfacePolicy.message == "Fetching watchlist, favorites, and history.")
    }

    @Test
    func downloadsLoadingPolicyShowsRootLoaderBeforeViewModelExists() {
        #expect(
            DownloadsLoadingSurfacePolicy.shouldShowRootLoading(
                hasViewModel: false,
                isLoading: false,
                groupCount: 0
            )
        )
    }

    @Test
    func downloadsLoadingPolicyShowsRootLoaderDuringInitialEmptyLoad() {
        #expect(
            DownloadsLoadingSurfacePolicy.shouldShowRootLoading(
                hasViewModel: true,
                isLoading: true,
                groupCount: 0
            )
        )
    }

    @Test
    func downloadsLoadingPolicyKeepsContentWhenGroupsAlreadyExist() {
        #expect(
            DownloadsLoadingSurfacePolicy.shouldShowRootLoading(
                hasViewModel: true,
                isLoading: true,
                groupCount: 3
            ) == false
        )

        #expect(
            DownloadsLoadingSurfacePolicy.shouldShowRootLoading(
                hasViewModel: true,
                isLoading: false,
                groupCount: 0
            ) == false
        )
    }

    @Test
    func explicitWatchEntryShowsEmptyWatchButKeepsReadErrorsDistinct() {
        #expect(DownloadsLoadingSurfacePolicy.showsWorkspace(groupCount: 0, selectedTab: .watch, hasReadError: false))
        #expect(!DownloadsLoadingSurfacePolicy.showsWorkspace(groupCount: 0, selectedTab: .watch, hasReadError: true))
        #expect(!DownloadsLoadingSurfacePolicy.showsWorkspace(groupCount: 0, selectedTab: .manage, hasReadError: false))
        #expect(!DownloadsLoadingSurfacePolicy.showsWorkspace(groupCount: 0, selectedTab: nil, hasReadError: false))
        #expect(DownloadsLoadingSurfacePolicy.showsWorkspace(groupCount: 1, selectedTab: .watch, hasReadError: true))
    }
}

@Suite("Loading Surface Contracts")
struct LoadingSurfaceContractTests {
    private func contents(of relativePath: String) throws -> String {
        let absolutePath = repoRootURL().appendingPathComponent(relativePath).path
        return try String(contentsOfFile: absolutePath, encoding: .utf8)
    }

    private func repoRootURL() -> URL {
        var url = TestSourceTree.url(#filePath).deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: url.appendingPathComponent("Package.swift").path) {
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        return url
    }
}
