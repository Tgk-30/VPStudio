import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@Suite("Discover featured title continuity")
@MainActor
struct DiscoverFeaturedWorkspaceTests {
    @Test func selectionSurvivesReorderAndBrowserWindowReconstruction() {
        let featured = DiscoverFeaturedWorkspace()
        let original = ["amber", "cobalt", "jade"]
        let firstWindow = featured.attach(lineup: original)
        #expect(featured.select("cobalt", in: original, owner: firstWindow))
        featured.detach(firstWindow)
        let refreshed = ["jade", "amber", "cobalt"]
        let secondWindow = featured.attach(lineup: refreshed)
        #expect(featured.selectedTitle(in: refreshed) == "cobalt")
        #expect(featured.rotationRequest(in: refreshed, owner: secondWindow)?.titleID == "cobalt")
        #expect(!featured.select("amber", in: original, owner: firstWindow))
        featured.detach(firstWindow)
        #expect(featured.rotationRequest(in: refreshed, owner: secondWindow) != nil)
    }

    @Test func temporaryFallbackDoesNotOverwriteTheChosenTitle() {
        let featured = DiscoverFeaturedWorkspace()
        let items = ["amber", "cobalt"]
        let owner = featured.attach(lineup: items)
        #expect(featured.select("cobalt", in: items, owner: owner))
        featured.updateLineup([], owner: owner)
        #expect(featured.selectedTitle(in: []) == nil)
        featured.updateLineup(["different"], owner: owner)
        #expect(featured.selectedTitle(in: ["different"]) == "different")
        #expect(featured.preferredTitleID == "cobalt")
        let completed = ["different", "cobalt", "amber"]
        featured.updateLineup(completed, owner: owner)
        #expect(featured.selectedTitle(in: completed) == "cobalt")
    }

    @Test func expiredRotationCannotOverwriteAUserChoiceOrNewLineup() throws {
        let featured = DiscoverFeaturedWorkspace()
        let items = ["one", "two", "three"]
        let owner = featured.attach(lineup: items)
        let request = try #require(featured.rotationRequest(in: items, owner: owner))
        #expect(featured.select("three", in: items, owner: owner))
        #expect(!featured.advance(request, in: items))
        let later = try #require(featured.rotationRequest(in: items, owner: owner))
        let reordered = ["three", "two", "one"]
        featured.updateLineup(reordered, owner: owner)
        #expect(!featured.advance(later, in: items))
        #expect(!featured.select("two", in: items, owner: owner))
        let current = try #require(featured.rotationRequest(in: reordered, owner: owner))
        #expect(featured.advance(current, in: reordered))
        #expect(featured.selectedTitle(in: reordered) == "two")
    }

    @Test func explicitlyChoosingTheVisibleTitleRevokesAnAlreadyScheduledAdvance() throws {
        let featured = DiscoverFeaturedWorkspace()
        let lineup = ["one", "two"]
        let owner = featured.attach(lineup: lineup)
        let old = try #require(featured.rotationRequest(in: lineup, owner: owner))
        #expect(featured.select("one", in: lineup, owner: owner))
        #expect(!featured.advance(old, in: lineup))
        #expect(featured.selectedTitle(in: lineup) == "one")
    }

    @Test func manualBrowsingHoldsRotationAcrossRemountUntilAnExplicitRelease() throws {
        let featured = DiscoverFeaturedWorkspace()
        let lineup = ["one", "two", "three"]
        let owner = featured.attach(lineup: lineup)
        let old = try #require(featured.rotationRequest(in: lineup, owner: owner))
        #expect(featured.select("two", in: lineup, owner: owner, holdRotation: true))
        #expect(featured.isRotationHeldBySelection)
        #expect(featured.rotationRequest(in: lineup, owner: owner) == nil)
        #expect(!featured.advance(old, in: lineup))
        featured.detach(owner)
        let remount = featured.attach(lineup: lineup)
        #expect(featured.selectedTitle(in: lineup) == "two")
        #expect(!featured.releaseSelectionHold(owner: owner))
        #expect(featured.rotationRequest(in: lineup, owner: remount) == nil)
        #expect(featured.releaseSelectionHold(owner: remount))
        #expect(!featured.isRotationHeldBySelection)
        let restarted = try #require(featured.rotationRequest(in: lineup, owner: remount))
        #expect(restarted != old && restarted.titleID == "two")
        #expect(featured.advance(restarted, in: lineup))
        #expect(featured.selectedTitle(in: lineup) == "three")
        #expect(featured.select("three", in: lineup, owner: remount, holdRotation: true))
        featured.reset()
        #expect(!featured.isRotationHeldBySelection)
    }

    @Test func recoveryHoldsTheFailedTitleAndRevokesARequestEvenAfterDismissal() throws {
        let featured = DiscoverFeaturedWorkspace()
        let lineup = ["one", "two", "three"]
        let owner = featured.attach(lineup: lineup)
        #expect(featured.select("two", in: lineup, owner: owner))
        let waiting = try #require(featured.rotationRequest(in: lineup, owner: owner))
        featured.setRecoveryPresented(true, owner: owner)
        featured.setRecoveryPresented(false, owner: UUID())
        #expect(featured.rotationRequest(in: lineup, owner: owner) == nil)
        #expect(!featured.advance(waiting, in: lineup))
        #expect(featured.selectedTitle(in: lineup) == "two")
        featured.setRecoveryPresented(false, owner: owner)
        #expect(!featured.advance(waiting, in: lineup))
        let next = try #require(featured.rotationRequest(in: lineup, owner: owner))
        #expect(next != waiting && featured.advance(next, in: lineup))
        #expect(featured.selectedTitle(in: lineup) == "three")

        featured.setRecoveryPresented(true, owner: owner)
        #expect(featured.select("one", in: lineup, owner: owner, holdRotation: true))
        featured.setRecoveryPresented(false, owner: owner)
        #expect(featured.selectedTitle(in: lineup) == "one")
        #expect(featured.rotationRequest(in: lineup, owner: owner) == nil)
    }

    #if os(visionOS)
    @Test func featuredRotationControlsReflowAtLargestTextWithoutRunningAnyAction() throws {
        let items = [Fixtures.mediaPreview(id: "first", title: "Amber Horizon"),
                     Fixtures.mediaPreview(id: "second", title: "Cobalt Passage")]
        let choices = DiscoverHeroPresentationPolicy.controlItems(for: items)
        for (name, width, size) in [("standard", CGFloat(640), DynamicTypeSize.large),
                                    ("largest", CGFloat(360), .accessibility5)] {
            for (state, rotating, held) in [("rotating", true, false), ("manual", false, false), ("recovery", true, true)] {
                var actions = 0
                let controls = DiscoverFeaturedTitleControls(choices: choices, selectedIndex: 1, autoplayEnabled: rotating,
                    allowsRotationControl: true, onSelect: { _ in actions += 1 }, onShowLineup: { actions += 1 },
                    onToggleAutoplay: { actions += 1 }, rotationTemporarilyBlocked: held)
                let render = ImageRenderer(content: controls.padding(20).frame(width: width).background(VPColor.abyss)
                    .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark))
                render.scale = 2
                let image = try #require(render.cgImage)
                #expect(image.width == Int(width * 2) && image.height >= 120)
                #expect(actions == 0)
                if let path = ProcessInfo.processInfo.environment["VPSTUDIO_FEATURED_ROTATION_OUTPUT"] {
                    let dir = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let bytes = try #require(UIImage(cgImage: image).pngData())
                    try bytes.write(to: dir.appending(path: "\(state)-\(name).png"))
                }
            }
        }
    }
    #endif

    @Test func inspectingLineupHoldsRotationAndClosingStartsAFullNewInterval() throws {
        let featured = DiscoverFeaturedWorkspace()
        let lineup = ["one", "two", "three"]
        let owner = featured.attach(lineup: lineup)
        let old = try #require(featured.rotationRequest(in: lineup, owner: owner))
        #expect(featured.setLineupPresented(true, owner: owner))
        #expect(featured.isLineupPresented(owner: owner))
        #expect(featured.rotationRequest(in: lineup, owner: owner) == nil)
        #expect(!featured.advance(old, in: lineup))
        #expect(featured.setLineupPresented(false, owner: owner))
        #expect(featured.preferredTitleID == nil)
        #expect(!featured.advance(old, in: lineup))
        let fresh = try #require(featured.rotationRequest(in: lineup, owner: owner))
        #expect(featured.advance(fresh, in: lineup))
        #expect(featured.selectedTitle(in: lineup) == "two")
    }

    @Test func lineupSelectionTracksCurrentIdentitiesAndCannotOutliveItsSurface() throws {
        let featured = DiscoverFeaturedWorkspace()
        let lineup = ["one", "two", "three"]
        let owner = featured.attach(lineup: lineup)
        #expect(featured.setLineupPresented(true, owner: owner))
        let replacementLineup = ["three", "two"]
        featured.updateLineup(replacementLineup, owner: owner)
        #expect(featured.isLineupPresented(owner: owner))
        #expect(!featured.select("one", in: lineup, owner: owner))
        #expect(featured.select("two", in: replacementLineup, owner: owner))

        featured.updateLineup(["two"], owner: owner)
        #expect(!featured.isLineupPresented(owner: owner))
        #expect(!featured.setLineupPresented(true, owner: owner))
        let remounted = featured.attach(lineup: lineup)
        #expect(!featured.isLineupPresented(owner: remounted))
        #expect(featured.selectedTitle(in: lineup) == "two")
        #expect(featured.setLineupPresented(true, owner: remounted))
        #expect(!featured.setLineupPresented(false, owner: owner))
        featured.detach(owner)
        #expect(featured.isLineupPresented(owner: remounted))
        featured.reset()
        #expect(!featured.isLineupPresented(owner: remounted))
        #expect(!featured.setLineupPresented(true, owner: remounted))
    }

    @Test func resetRevokesOldOwnerAndClearsTheSelection() throws {
        let featured = DiscoverFeaturedWorkspace()
        let lineup = ["one", "two"]
        let preReset = featured.attach(lineup: lineup)
        #expect(featured.select("two", in: lineup, owner: preReset))
        let oldRotation = try #require(featured.rotationRequest(in: lineup, owner: preReset))
        let oldGeneration = featured.resetGeneration
        featured.reset()
        #expect(featured.resetGeneration != oldGeneration)
        let replacement = featured.attach(lineup: lineup)
        #expect(!featured.advance(oldRotation, in: lineup))
        #expect(!featured.select("two", in: lineup, owner: preReset))
        #expect(featured.rotationRequest(in: lineup, owner: replacement)?.titleID == "one")
    }
}
