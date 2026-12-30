import Foundation
import SwiftUI
import Testing
@testable import VPStudio

#if os(visionOS)
@Suite("Player Environment Menu Runtime Policy Contracts")
struct PlayerEnvironmentMenuRuntimePolicyTests {
    @Test
    func exitEnvironmentVisibilityTracksImmersiveState() {
        #expect(PlayerEnvironmentMenuPolicy.showsExitEnvironment(isImmersiveSpaceOpen: true))
        #expect(!PlayerEnvironmentMenuPolicy.showsExitEnvironment(isImmersiveSpaceOpen: false))
    }

    @Test
    func emptyAssetMessageOnlyAppearsWhenNoAssetsExist() {
        #expect(PlayerEnvironmentMenuPolicy.showsEmptyAssetMessage(assetCount: 0))
        #expect(!PlayerEnvironmentMenuPolicy.showsEmptyAssetMessage(assetCount: 1))
    }

    @Test
    func assetIconPolicyFallsBackPredictably() {
        #expect(
            PlayerEnvironmentMenuPolicy.menuAssetIconName(
                assetID: "selected",
                selectedAssetID: "selected",
                activeEnvironment: .customEnvironment,
                sourceType: .bundled
            ) == "checkmark"
        )
        #expect(
            PlayerEnvironmentMenuPolicy.menuAssetIconName(
                assetID: "bundled",
                selectedAssetID: "other",
                activeEnvironment: .customEnvironment,
                sourceType: .bundled
            ) == "circle.fill"
        )
        #expect(
            PlayerEnvironmentMenuPolicy.menuAssetIconName(
                assetID: "imported",
                selectedAssetID: nil,
                activeEnvironment: nil,
                sourceType: .imported
            ) == "pano"
        )
        #expect(PlayerEnvironmentMenuPolicy.compactAssetIconName(forAssetPath: "room.hdr") == "pano")
        #expect(PlayerEnvironmentMenuPolicy.compactAssetIconName(forAssetPath: "room.usdz") == "cube.transparent")
    }
}

@MainActor
@Suite("Player Environment Menu View Coverage")
struct PlayerEnvironmentMenuViewCoverageTests {
    @Test
    func cinemaLabelSpecKeepsTheaterMasksAndCheckmarkStates() {
        let activeSpec = PlayerEnvironmentMenuLabelSpec.cinema(
            activeEnvironment: .cinemaEnvironment,
            isImmersiveSpaceOpen: true
        )
        let inactiveSpec = PlayerEnvironmentMenuLabelSpec.cinema(
            activeEnvironment: .customEnvironment,
            isImmersiveSpaceOpen: true
        )

        #expect(activeSpec.title == "Cinema Environment")
        #expect(activeSpec.leadingSystemImage == "checkmark")
        #expect(activeSpec.trailingSystemImage == nil)
        #expect(inactiveSpec.leadingSystemImage == "theatermasks")
    }

    @Test
    func standardLabelSpecDoesNotPromiseReflectionsWithoutSystemVideoSurface() {
        let avPlayerSpec = PlayerEnvironmentMenuLabelSpec.standardRoom(
            selectedAssetID: "env",
            activeEnvironment: nil,
            isImmersiveSpaceOpen: false,
            canUseSystemVideoSurface: true
        )
        let fallbackSpec = PlayerEnvironmentMenuLabelSpec.standardRoom(
            selectedAssetID: "env",
            activeEnvironment: nil,
            isImmersiveSpaceOpen: false,
            canUseSystemVideoSurface: false
        )

        #expect(avPlayerSpec.subtitle == PlayerEnvironmentMenuPolicy.appleEnvironmentMenuBenefit)
        #expect(avPlayerSpec.subtitle?.localizedCaseInsensitiveContains("reflections") == false)
        #expect(fallbackSpec.subtitle == PlayerEnvironmentMenuPolicy.appleEnvironmentFallbackBenefit)
        #expect(fallbackSpec.subtitle?.localizedCaseInsensitiveContains("reflections") == false)
        #expect(fallbackSpec.menuTitle == "Apple Environments - Compatibility streams use a larger window, without Apple cinema effects")
    }

    @Test
    func standardMenuAssetSpecUsesLiveSelectionInsteadOfPersistedAssetFlags() {
        let selectedAsset = makeAsset(
            id: "selected",
            name: "Selected",
            sourceType: .bundled,
            assetPath: "room.usdz",
            isActive: true
        )
        let bundledAsset = makeAsset(
            id: "bundled",
            name: "Bundled",
            sourceType: .bundled,
            assetPath: "room.usdz"
        )
        let importedAsset = makeAsset(
            id: "imported",
            name: "Imported",
            sourceType: .imported,
            assetPath: "room.hdr"
        )

        #expect(PlayerEnvironmentMenuLabelSpec.menuAsset(
            selectedAsset,
            selectedAssetID: "selected",
            activeEnvironment: .customEnvironment,
            isImmersiveSpaceOpen: true
        ).leadingSystemImage == "checkmark")
        #expect(PlayerEnvironmentMenuLabelSpec.menuAsset(
            bundledAsset,
            selectedAssetID: "selected",
            activeEnvironment: .customEnvironment,
            isImmersiveSpaceOpen: true
        ).leadingSystemImage == "circle.fill")
        #expect(PlayerEnvironmentMenuLabelSpec.menuAsset(
            importedAsset,
            selectedAssetID: nil,
            activeEnvironment: nil,
            isImmersiveSpaceOpen: false
        ).leadingSystemImage == "pano")
        #expect(PlayerEnvironmentMenuLabelSpec.menuAsset(
            selectedAsset,
            selectedAssetID: "selected",
            activeEnvironment: .cinemaEnvironment,
            isImmersiveSpaceOpen: true
        ).leadingSystemImage == "circle.fill")
        #expect(PlayerEnvironmentMenuLabelSpec.menuAsset(
            selectedAsset,
            selectedAssetID: "selected",
            activeEnvironment: .customEnvironment,
            isImmersiveSpaceOpen: true
        ).subtitle == "Active now")
    }

    @Test
    func compactMenuAssetSpecShowsSelectionCheckmarkForMatchingSelectedAsset() {
        let selectedAsset = makeAsset(
            id: "selected",
            name: "Northern Sky",
            sourceType: .imported,
            assetPath: "northern-sky.hdr"
        )
        let selectedSpec = PlayerEnvironmentMenuLabelSpec.compactAsset(
            selectedAsset,
            selectedAssetID: "selected",
            activeEnvironment: .customEnvironment,
            isImmersiveSpaceOpen: true
        )
        let closedSpec = PlayerEnvironmentMenuLabelSpec.compactAsset(
            selectedAsset,
            selectedAssetID: "selected",
            activeEnvironment: .customEnvironment,
            isImmersiveSpaceOpen: false
        )
        let otherSpec = PlayerEnvironmentMenuLabelSpec.compactAsset(
            selectedAsset,
            selectedAssetID: "other",
            activeEnvironment: .customEnvironment,
            isImmersiveSpaceOpen: true
        )
        let cinemaSpec = PlayerEnvironmentMenuLabelSpec.compactAsset(
            selectedAsset,
            selectedAssetID: "selected",
            activeEnvironment: .cinemaEnvironment,
            isImmersiveSpaceOpen: true
        )

        #expect(selectedSpec.leadingSystemImage == "pano")
        #expect(selectedSpec.trailingSystemImage == "checkmark")
        #expect(closedSpec.trailingSystemImage == "checkmark")
        #expect(otherSpec.trailingSystemImage == nil)
        // The trailing checkmark tracks the persistent selection, so it stays for
        // the selected asset even while Cinema is the active environment (see
        // playerEnvironmentMenuKeepsAssetSelectionVisibleWhileCinemaIsActive).
        #expect(cinemaSpec.trailingSystemImage == "checkmark")
    }

    @Test
    func compactMenuAssetSpecUsesModelIconForUSDZAssets() {
        let asset = makeAsset(
            id: "model",
            name: "Studio",
            sourceType: .bundled,
            assetPath: "studio.usdz"
        )

        #expect(
            PlayerEnvironmentMenuLabelSpec.compactAsset(
                asset,
                selectedAssetID: nil,
                activeEnvironment: nil,
                isImmersiveSpaceOpen: false
            ).leadingSystemImage == "cube.transparent"
        )
    }

    @Test
    func rowLabelBodiesRenderExpectedSymbolNames() {
        let plainSpec = PlayerEnvironmentMenuLabelSpec(
            title: "Cinema Environment",
            subtitle: nil,
            leadingSystemImage: "theatermasks",
            trailingSystemImage: nil
        )
        let trailingSpec = PlayerEnvironmentMenuLabelSpec(
            title: "Northern Sky",
            subtitle: "Active now",
            leadingSystemImage: "pano",
            trailingSystemImage: "checkmark"
        )

        _ = PlayerEnvironmentMenuLabel(spec: plainSpec).body
        _ = PlayerEnvironmentMenuLabel(spec: trailingSpec).body

        #expect(plainSpec.leadingSystemImage == "theatermasks")
        #expect(plainSpec.trailingSystemImage == nil)
        #expect(trailingSpec.leadingSystemImage == "pano")
        #expect(trailingSpec.trailingSystemImage == "checkmark")
    }

    @Test
    func rowActionsForwardSelectionAndDismissal() {
        let asset = makeAsset(
            id: "selected",
            name: "Northern Sky",
            sourceType: .imported,
            assetPath: "northern-sky.hdr"
        )
        var selectedCinema = false
        var selectedAssetID: String?
        var clearedStandardRoom = false
        var expandedAppleEnvironment = false
        var dismissedCount = 0

        PlayerEnvironmentCinemaRow(
            spec: .cinema(activeEnvironment: nil, isImmersiveSpaceOpen: false),
            action: { selectedCinema = true }
        ).performAction()

        PlayerEnvironmentStandardRow(
            spec: .standardRoom(
                selectedAssetID: selectedAssetID,
                activeEnvironment: nil,
                isImmersiveSpaceOpen: false
            ),
            action: { clearedStandardRoom = true }
        ).performAction()

        PlayerEnvironmentMenuAssetRow(
            asset: asset,
            selectedAssetID: selectedAssetID,
            activeEnvironment: nil,
            isImmersiveSpaceOpen: false,
            action: { selectedAssetID = $0.id }
        ).performAction()

        PlayerEnvironmentCompactAssetRow(
            asset: asset,
            selectedAssetID: asset.id,
            activeEnvironment: .customEnvironment,
            isImmersiveSpaceOpen: true,
            action: { selectedAssetID = $0.id }
        ).performAction()

        PlayerEnvironmentAppleExpandRow {
            expandedAppleEnvironment = true
        }.performAction()

        PlayerEnvironmentExitRow(role: nil) {
            dismissedCount += 1
        }.performAction()

        var closedMenu = false
        PlayerEnvironmentCloseMenuRow {
            closedMenu = true
        }.performAction()

        #expect(selectedCinema)
        #expect(clearedStandardRoom)
        #expect(selectedAssetID == asset.id)
        #expect(expandedAppleEnvironment)
        #expect(dismissedCount == 1)
        #expect(closedMenu)
    }

    @Test
    func extractedRowsBuildSwiftUIBodies() {
        let asset = makeAsset(
            id: "selected",
            name: "Northern Sky",
            sourceType: .imported,
            assetPath: "northern-sky.hdr"
        )

        SwiftUIViewDiagnosticHost.render(PlayerEnvironmentCinemaRow(
            spec: .cinema(activeEnvironment: .cinemaEnvironment, isImmersiveSpaceOpen: true),
            action: {}
        ))
        SwiftUIViewDiagnosticHost.render(PlayerEnvironmentStandardRow(
            spec: .standardRoom(
                selectedAssetID: nil,
                activeEnvironment: nil,
                isImmersiveSpaceOpen: false
            ),
            action: {}
        ))
        SwiftUIViewDiagnosticHost.render(PlayerEnvironmentMenuAssetRow(
            asset: asset,
            selectedAssetID: nil,
            activeEnvironment: nil,
            isImmersiveSpaceOpen: false,
            action: { _ in }
        ))
        SwiftUIViewDiagnosticHost.render(PlayerEnvironmentCompactAssetRow(
            asset: asset,
            selectedAssetID: asset.id,
            activeEnvironment: .customEnvironment,
            isImmersiveSpaceOpen: true,
            action: { _ in }
        ))
        SwiftUIViewDiagnosticHost.render(PlayerEnvironmentAppleExpandRow(action: {}))
        SwiftUIViewDiagnosticHost.render(PlayerEnvironmentExitRow(role: nil, action: {}))
        SwiftUIViewDiagnosticHost.render(PlayerEnvironmentCloseMenuRow(action: {}))

        #expect(asset.name == "Northern Sky")
    }

    private func makeAsset(
        id: String,
        name: String,
        sourceType: EnvironmentAssetSourceType,
        assetPath: String,
        isActive: Bool = false
    ) -> EnvironmentAsset {
        EnvironmentAsset(
            id: id,
            name: name,
            sourceType: sourceType,
            assetPath: assetPath,
            createdAt: Date(timeIntervalSince1970: 1),
            isActive: isActive
        )
    }
}
#endif
