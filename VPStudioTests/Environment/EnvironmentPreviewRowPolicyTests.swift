#if os(visionOS)
import Foundation
import Testing
@testable import VPStudio

@Suite("Environment Preview Row Policy")
struct EnvironmentPreviewRowPolicyTests {
    @Test
    func importPromptAppearsUntilUserHasImportedAssets() {
        let bundled = EnvironmentAsset(
            id: "bundled",
            name: "Sky Dome",
            sourceType: .bundled,
            assetPath: "bundle://SkyDome.usdz"
        )
        let imported = EnvironmentAsset(
            id: "imported",
            name: "Imported Sky",
            sourceType: .imported,
            assetPath: "/tmp/imported-sky.hdr"
        )

        #expect(EnvironmentPreviewRowPolicy.shouldShowImportPrompt(environments: []))
        #expect(EnvironmentPreviewRowPolicy.shouldShowImportPrompt(environments: [bundled]))
        #expect(!EnvironmentPreviewRowPolicy.shouldShowImportPrompt(environments: [bundled, imported]))
    }

    @Test
    func providerIconsUseNeutralPublicationSafeSymbols() throws {
        #expect(EnvironmentPreviewRowPolicy.providerIconName(for: .official) == "checkmark.seal")
        #expect(EnvironmentPreviewRowPolicy.providerIconName(for: .github) == "shippingbox")
        #expect(EnvironmentPreviewRowPolicy.providerIconName(for: .polyHaven) == "pano")
    }

    @Test
    func brightRoomPickerSurfacesStayLegibleWithoutBecomingOpaquePanels() {
        #expect(EnvironmentPreviewLayoutPolicy.roomLegibilityBackdropOpacity >= 0.16)
        #expect(EnvironmentPreviewLayoutPolicy.roomLegibilityBackdropOpacity <= 0.20)
        #expect(EnvironmentPreviewLayoutPolicy.roomLegibilityPanelOpacity >= 0.62)
        #expect(EnvironmentPreviewLayoutPolicy.roomLegibilityPanelOpacity <= 0.66)
        #expect(EnvironmentPreviewLayoutPolicy.roomLegibilityRowOpacity >= 0.58)
        #expect(EnvironmentPreviewLayoutPolicy.roomLegibilityRowOpacity <= 0.62)
        #expect(EnvironmentPreviewLayoutPolicy.roomLegibilityStrokeOpacity >= 0.28)
        #expect(EnvironmentPreviewLayoutPolicy.roomLegibilityStrokeOpacity <= 0.32)
        #expect(EnvironmentPreviewLayoutPolicy.roomLegibilitySecondaryTextOpacity >= 0.92)
        #expect(EnvironmentPreviewLayoutPolicy.roomLegibilitySecondaryTextOpacity <= 0.96)
    }

    @Test
    func appleEnvironmentCopyExplainsTheActualPlaybackPathWithoutClaimingActivation() {
        #expect(EnvironmentPreviewRowPolicy.appleEnvironmentTitle == "Apple Environments")
        #expect(EnvironmentPreviewRowPolicy.appleEnvironmentTypeLabel == "Apple’s player")
        #expect(EnvironmentPreviewRowPolicy.appleEnvironmentBenefitLabel == "Choose in Apple’s player")
        #expect(EnvironmentPreviewRowPolicy.appleEnvironmentDetailText.contains("during playback"))
        #expect(EnvironmentPreviewRowPolicy.appleEnvironmentPickerSubtitle.contains("separate app environments"))
        let instructions = EnvironmentPreviewRowPolicy.appleEnvironmentSelectedBody
        #expect(instructions.contains("Expand"))
        #expect(instructions.contains("mountain button"))
        #expect(instructions.contains("Movie Window clears the app environment instead"))
        #expect(!instructions.localizedCaseInsensitiveContains("reflections"))
        #expect(!instructions.contains("system-owned window"))
    }

    @Test
    func detectsHdriAssetsByExtensionCaseInsensitively() {
        #expect(EnvironmentPreviewRowPolicy.isHDRIAsset(assetPath: "/assets/sky.hdr"))
        #expect(EnvironmentPreviewRowPolicy.isHDRIAsset(assetPath: "/assets/sky.EXR"))
        #expect(EnvironmentPreviewRowPolicy.isHDRIAsset(assetPath: "/assets/sky.PNG"))
        #expect(EnvironmentPreviewRowPolicy.isHDRIAsset(assetPath: "/assets/sky.jpeg"))
        #expect(EnvironmentPreviewRowPolicy.isHDRIAsset(assetPath: "/assets/folder/scene.HdR"))
        #expect(EnvironmentPreviewRowPolicy.isHDRIAsset(assetPath: "/assets/scene.usdz") == false)
        #expect(EnvironmentPreviewRowPolicy.isHDRIAsset(assetPath: "/assets/scene") == false)
    }

    @Test
    func distinguishesHdrPanoramasFromLdrPanoramasForLabels() {
        #expect(EnvironmentPreviewRowPolicy.isHDRAsset(assetPath: "/assets/sky.hdr"))
        #expect(EnvironmentPreviewRowPolicy.isHDRAsset(assetPath: "/assets/sky.exr"))
        #expect(!EnvironmentPreviewRowPolicy.isHDRAsset(assetPath: "/assets/sky.png"))
    }

    @Test
    func picksHdriAndSceneIconsFromAssetPath() {
        #expect(EnvironmentPreviewRowPolicy.assetTypeIconName(forAssetPath: "/assets/sky.hdr") == "pano")
        #expect(EnvironmentPreviewRowPolicy.assetTypeIconName(forAssetPath: "/assets/room.usdz") == "cube.transparent")
    }

    @Test
    func fallbackArtworkIconsStayVisibleOnDarkEnvironmentCards() throws {
        #expect(EnvironmentPreviewFallbackArtworkKind.standardRoom.iconName == "visionpro")
        #expect(EnvironmentPreviewFallbackArtworkKind.cinema.iconName == "theatermasks.fill")
        #expect(EnvironmentPreviewFallbackArtworkKind.bundledEnvironment.iconName == "sparkles")
        #expect(EnvironmentPreviewFallbackArtworkKind.panorama.iconName == "pano.fill")
        #expect(EnvironmentPreviewFallbackArtworkKind.scene.iconName == "cube.transparent.fill")
        #expect(EnvironmentPreviewFallbackArtworkKind.standardRoom.iconOpacity >= 0.62)
        #expect(EnvironmentPreviewFallbackArtworkKind.cinema.iconOpacity >= 0.66)
        #expect(EnvironmentPreviewFallbackArtworkKind.bundledEnvironment.iconOpacity >= 0.68)
        #expect(EnvironmentPreviewFallbackArtworkKind.panorama.iconOpacity >= 0.70)
        #expect(EnvironmentPreviewFallbackArtworkKind.scene.iconOpacity >= 0.66)
    }

    @Test
    func fallbackArtworkDifferentiatesBuiltInPanoramaAndSceneCards() throws {
        #expect(
            EnvironmentPreviewRowPolicy.fallbackArtworkKind(
                sourceType: .bundled,
                assetPath: "/assets/anything.usdz"
            ) == .bundledEnvironment
        )
        #expect(
            EnvironmentPreviewRowPolicy.fallbackArtworkKind(
                sourceType: .imported,
                assetPath: "/assets/sky.hdr"
            ) == .panorama
        )
        #expect(
            EnvironmentPreviewRowPolicy.fallbackArtworkKind(
                sourceType: .imported,
                assetPath: "/assets/room.usdz"
            ) == .scene
        )

        let asset = EnvironmentAsset(
            id: "asset-a",
            name: "Starlight Cinema",
            sourceType: .bundled,
            assetPath: "bundle://Starlight.usdz"
        )
        let paletteIndex = EnvironmentPreviewRowPolicy.fallbackPaletteIndex(for: asset, paletteCount: 4)
        #expect(paletteIndex >= 0)
        #expect(paletteIndex < 4)
        #expect(paletteIndex == EnvironmentPreviewRowPolicy.fallbackPaletteIndex(for: asset, paletteCount: 4))
        #expect(EnvironmentPreviewRowPolicy.fallbackPaletteIndex(for: asset, paletteCount: 0) == 0)
    }

    @Test
    func labelsBundledAssetsAsBuiltInRegardlessOfExtension() {
        #expect(
            EnvironmentPreviewRowPolicy.assetTypeLabel(
                sourceType: .bundled,
                assetPath: "/assets/anything.hdr"
            ) == "Built-in"
        )
        #expect(
            EnvironmentPreviewRowPolicy.assetTypeLabel(
                sourceType: .bundled,
                assetPath: "/assets/anything.usdz"
            ) == "Built-in"
        )
    }

    @Test
    func labelsImportedAssetsByClassification() {
        #expect(
            EnvironmentPreviewRowPolicy.assetTypeLabel(
                sourceType: .imported,
                assetPath: "/assets/anything.hdr"
            ) == "HDRI"
        )
        #expect(
            EnvironmentPreviewRowPolicy.assetTypeLabel(
                sourceType: .imported,
                assetPath: "/assets/anything.png"
            ) == "Panorama"
        )
        #expect(
            EnvironmentPreviewRowPolicy.assetTypeLabel(
                sourceType: .imported,
                assetPath: "/assets/anything.reality"
            ) == "3D Scene"
        )
    }

    @Test
    func importedAssetDetailLabelUsesTypeAndDecodedFileNameWithoutFullPath() {
        let asset = EnvironmentAsset(
            id: "asset",
            name: "Cinema Hall",
            sourceType: .imported,
            assetPath: "/Users/test/Library/Application Support/VPStudio/Environments/Cinema%20Hall.hdr"
        )

        let label = EnvironmentPreviewRowPolicy.assetDetailLabel(for: asset)

        #expect(label == "HDRI • Cinema Hall.hdr")
        #expect(!label.contains("/Users/test"))
        #expect(!label.contains("Application Support"))
    }

    @Test
    func bundledAssetDetailLabelUsesTypeOnly() {
        let asset = EnvironmentAsset(
            id: "bundled",
            name: "Sky Dome",
            sourceType: .bundled,
            assetPath: "bundle://SkyDome.usdz"
        )

        #expect(EnvironmentPreviewRowPolicy.assetDetailLabel(for: asset) == "Built-in")
    }

    @Test
    func standardRoomStatusIsCurrentOnlyForClosedUnselectedPlayback() {
        #expect(
            EnvironmentPreviewRowPolicy.standardRoomStatus(
                selectedAssetID: nil,
                activeEnvironment: nil,
                isImmersiveSpaceOpen: false
            ) == .current
        )
        #expect(
            EnvironmentPreviewRowPolicy.standardRoomStatus(
                selectedAssetID: "imported-hdri",
                activeEnvironment: nil,
                isImmersiveSpaceOpen: false
            ) == .inactive
        )
        #expect(
            EnvironmentPreviewRowPolicy.standardRoomStatus(
                selectedAssetID: nil,
                activeEnvironment: nil,
                isImmersiveSpaceOpen: true
            ) == .inactive
        )
        #expect(
            EnvironmentPreviewRowPolicy.standardRoomStatus(
                selectedAssetID: nil,
                activeEnvironment: .cinemaEnvironment,
                isImmersiveSpaceOpen: false
            ) == .inactive
        )
        #expect(
            EnvironmentPreviewRowPolicy.standardRoomStatus(
                selectedAssetID: nil,
                activeEnvironment: .customEnvironment,
                isImmersiveSpaceOpen: false
            ) == .inactive
        )
    }

    @Test
    func effectiveSelectedAssetIDFallsBackToActiveCatalogAsset() {
        let appStateAsset = EnvironmentAsset(
            id: "app-state-selection",
            name: "App State Selection",
            sourceType: .imported,
            assetPath: "/tmp/app-state.hdr"
        )
        let activeAsset = EnvironmentAsset(
            id: "catalog-active-hdri",
            name: "Active HDRI",
            sourceType: .imported,
            assetPath: "/tmp/active.hdr",
            isActive: true
        )
        let inactiveAsset = EnvironmentAsset(
            id: "inactive-hdri",
            name: "Inactive HDRI",
            sourceType: .imported,
            assetPath: "/tmp/inactive.hdr"
        )

        #expect(EnvironmentPreviewRowPolicy.effectiveSelectedAssetID(
            appStateSelectedID: " app-state-selection ",
            assets: [appStateAsset, activeAsset]
        ) == "app-state-selection")
        #expect(EnvironmentPreviewRowPolicy.effectiveSelectedAssetID(
            appStateSelectedID: nil,
            assets: [inactiveAsset, activeAsset]
        ) == "catalog-active-hdri")
        #expect(EnvironmentPreviewRowPolicy.effectiveSelectedAssetID(
            appStateSelectedID: "  ",
            assets: [inactiveAsset]
        ) == nil)
        #expect(EnvironmentPreviewRowPolicy.effectiveSelectedAsset(
            appStateSelectedAsset: nil,
            assets: [inactiveAsset, activeAsset]
        )?.id == "catalog-active-hdri")
        #expect(EnvironmentPreviewRowPolicy.effectiveSelectedAsset(
            appStateSelectedAsset: appStateAsset,
            assets: [appStateAsset, activeAsset]
        )?.id == "app-state-selection")
    }

    @Test
    func staleAppStateSelectionFallsBackToLoadedCatalogState() {
        let staleAppStateAsset = EnvironmentAsset(
            id: "missing-selection",
            name: "Deleted Environment",
            sourceType: .imported,
            assetPath: "/tmp/deleted.hdr"
        )
        let activeAsset = EnvironmentAsset(
            id: "catalog-active-hdri",
            name: "Active HDRI",
            sourceType: .imported,
            assetPath: "/tmp/active.hdr",
            isActive: true
        )
        let inactiveAsset = EnvironmentAsset(
            id: "inactive-hdri",
            name: "Inactive HDRI",
            sourceType: .imported,
            assetPath: "/tmp/inactive.hdr"
        )

        #expect(EnvironmentPreviewRowPolicy.effectiveSelectedAssetID(
            appStateSelectedID: staleAppStateAsset.id,
            assets: [inactiveAsset, activeAsset]
        ) == activeAsset.id)
        #expect(EnvironmentPreviewRowPolicy.effectiveSelectedAsset(
            appStateSelectedAsset: staleAppStateAsset,
            assets: [inactiveAsset, activeAsset]
        )?.id == activeAsset.id)
        #expect(EnvironmentPreviewRowPolicy.effectiveSelectedAssetID(
            appStateSelectedID: staleAppStateAsset.id,
            assets: [inactiveAsset]
        ) == nil)
        #expect(EnvironmentPreviewRowPolicy.effectiveSelectedAsset(
            appStateSelectedAsset: staleAppStateAsset,
            assets: [inactiveAsset]
        ) == nil)
        #expect(EnvironmentPreviewRowPolicy.standardRoomStatus(
            selectedAssetID: EnvironmentPreviewRowPolicy.effectiveSelectedAssetID(
                appStateSelectedID: staleAppStateAsset.id,
                assets: [inactiveAsset]
            ),
            activeEnvironment: nil,
            isImmersiveSpaceOpen: false
        ) == .current)
        #expect(EnvironmentPreviewRowPolicy.effectiveSelectedAssetID(
            appStateSelectedID: staleAppStateAsset.id,
            assets: []
        ) == staleAppStateAsset.id)
    }

    @Test
    func activeCatalogFallbackKeepsStandardRoomInactive() {
        let activeAsset = EnvironmentAsset(
            id: "catalog-active-hdri",
            name: "Active HDRI",
            sourceType: .imported,
            assetPath: "/tmp/active.hdr",
            isActive: true
        )
        let selectedAssetID = EnvironmentPreviewRowPolicy.effectiveSelectedAssetID(
            appStateSelectedID: nil,
            assets: [activeAsset]
        )

        #expect(
            EnvironmentPreviewRowPolicy.standardRoomStatus(
                selectedAssetID: selectedAssetID,
                activeEnvironment: nil,
                isImmersiveSpaceOpen: false
            ) == .inactive
        )
        #expect(
            EnvironmentPreviewRowPolicy.assetStatus(
                assetID: "catalog-active-hdri",
                selectedAssetID: selectedAssetID,
                activeEnvironment: nil,
                isImmersiveSpaceOpen: false
            ) == .selected
        )
    }

    @Test
    func cinemaStatusRequiresTheCinemaImmersiveSpaceToBeOpen() {
        #expect(
            EnvironmentPreviewRowPolicy.cinemaStatus(
                activeEnvironment: .cinemaEnvironment,
                isImmersiveSpaceOpen: true
            ) == .active
        )
        #expect(
            EnvironmentPreviewRowPolicy.cinemaStatus(
                activeEnvironment: .cinemaEnvironment,
                isImmersiveSpaceOpen: false
            ) == .inactive
        )
        #expect(
            EnvironmentPreviewRowPolicy.cinemaStatus(
                activeEnvironment: .hdriSkybox,
                isImmersiveSpaceOpen: true
            ) == .inactive
        )
    }

    @Test
    func assetStatusDistinguishesSelectedFromOpenCustomEnvironment() {
        #expect(
            EnvironmentPreviewRowPolicy.assetStatus(
                assetID: "imported-hdri",
                selectedAssetID: "imported-hdri",
                activeEnvironment: nil,
                isImmersiveSpaceOpen: false
            ) == .selected
        )
        #expect(
            EnvironmentPreviewRowPolicy.assetStatus(
                assetID: "imported-hdri",
                selectedAssetID: "imported-hdri",
                activeEnvironment: .hdriSkybox,
                isImmersiveSpaceOpen: true
            ) == .active
        )
        #expect(
            EnvironmentPreviewRowPolicy.assetStatus(
                assetID: "imported-hdri",
                selectedAssetID: "other-hdri",
                activeEnvironment: .hdriSkybox,
                isImmersiveSpaceOpen: true
            ) == .inactive
        )
        #expect(
            EnvironmentPreviewRowPolicy.assetStatus(
                assetID: "imported-hdri",
                selectedAssetID: "imported-hdri",
                activeEnvironment: .cinemaEnvironment,
                isImmersiveSpaceOpen: true
            ) == .selected
        )
        #expect(
            EnvironmentPreviewRowPolicy.assetStatus(
                assetID: "imported-hdri",
                selectedAssetID: "imported-hdri",
                activeEnvironment: nil,
                isImmersiveSpaceOpen: true
            ) == .selected
        )
        #expect(
            EnvironmentPreviewRowPolicy.assetStatus(
                assetID: "imported-hdri",
                selectedAssetID: "imported-hdri",
                activeEnvironment: .customEnvironment,
                isImmersiveSpaceOpen: true
            ) == .active
        )
        #expect(
            EnvironmentPreviewRowPolicy.assetStatus(
                assetID: "   ",
                selectedAssetID: nil,
                activeEnvironment: nil,
                isImmersiveSpaceOpen: false
            ) == .inactive
        )
    }

    @Test
    func statusChipsDistinguishCurrentSelectedAndActiveStates() throws {
        #expect(EnvironmentPreviewCardStatus.inactive.chip?.title == nil)
        #expect(EnvironmentPreviewCardStatus.current.chip?.title == "Current")
        #expect(EnvironmentPreviewCardStatus.current.chip?.systemImage == "checkmark.circle.fill")
        #expect(EnvironmentPreviewCardStatus.selected.chip?.title == "Selected")
        #expect(EnvironmentPreviewCardStatus.selected.chip?.systemImage == "checkmark.circle")
        #expect(EnvironmentPreviewCardStatus.active.chip?.title == "Active")
        #expect(EnvironmentPreviewCardStatus.active.chip?.systemImage == "play.circle.fill")
    }

    @Test
    func thumbnailSourcesPreferExplicitPreviewThenThumbnailThenDecodablePanorama() {
        let bundled = EnvironmentAsset(
            id: "builtin",
            name: "Built In",
            sourceType: .bundled,
            assetPath: "bundle://SkyDome.usdz",
            previewImagePath: "bundle://SkyDomePreview.png"
        )
        let importedPanorama = EnvironmentAsset(
            id: "pano",
            name: "Imported",
            sourceType: .imported,
            assetPath: "/tmp/pano.jpg",
            thumbnailPath: "/tmp/pano-thumb.jpg",
            previewImagePath: "/tmp/pano-preview.jpg"
        )
        let importedScene = EnvironmentAsset(
            id: "scene",
            name: "Scene",
            sourceType: .imported,
            assetPath: "/tmp/scene.usdz",
            thumbnailPath: "/tmp/scene-thumb.jpg"
        )
        let duplicatedSources = EnvironmentAsset(
            id: "duplicate",
            name: "Duplicate",
            sourceType: .imported,
            assetPath: "/tmp/duplicate.jpg",
            thumbnailPath: " /tmp/duplicate.jpg ",
            previewImagePath: "/tmp/duplicate.jpg"
        )

        #expect(EnvironmentPreviewRowPolicy.thumbnailSourcePaths(for: bundled) == ["bundle://SkyDomePreview.png"])
        #expect(EnvironmentPreviewRowPolicy.thumbnailSourcePaths(for: importedPanorama) == [
            "/tmp/pano-preview.jpg",
            "/tmp/pano-thumb.jpg",
            "/tmp/pano.jpg",
        ])
        #expect(EnvironmentPreviewRowPolicy.thumbnailSourcePaths(for: importedScene) == ["/tmp/scene-thumb.jpg"])
        #expect(EnvironmentPreviewRowPolicy.thumbnailSourcePaths(for: duplicatedSources) == ["/tmp/duplicate.jpg"])
    }

    @Test
    func thumbnailLoadIdentityTracksPreviewThumbnailAndAssetSources() {
        let withPreview = EnvironmentAsset(
            id: "pano",
            name: "Imported",
            sourceType: .imported,
            assetPath: "/tmp/pano.jpg",
            thumbnailPath: "/tmp/pano-thumb.jpg",
            previewImagePath: "/tmp/pano-preview.jpg"
        )
        let updatedPreview = EnvironmentAsset(
            id: "pano",
            name: "Imported",
            sourceType: .imported,
            assetPath: "/tmp/pano.jpg",
            thumbnailPath: "/tmp/pano-thumb.jpg",
            previewImagePath: "/tmp/pano-preview-v2.jpg"
        )
        let sceneWithoutThumbnail = EnvironmentAsset(
            id: "scene",
            name: "Scene",
            sourceType: .imported,
            assetPath: " /tmp/scene.usdz "
        )

        #expect(EnvironmentPreviewRowPolicy.thumbnailLoadID(for: withPreview) == [
            "/tmp/pano-preview.jpg",
            "/tmp/pano-thumb.jpg",
            "/tmp/pano.jpg",
        ].joined(separator: "\u{1F}"))
        #expect(EnvironmentPreviewRowPolicy.thumbnailLoadID(for: withPreview) != EnvironmentPreviewRowPolicy.thumbnailLoadID(for: updatedPreview))
        #expect(EnvironmentPreviewRowPolicy.thumbnailLoadID(for: sceneWithoutThumbnail) == "/tmp/scene.usdz")
    }

    @Test
    func thumbnailReadabilityRejectsDirectoriesSymlinksAndMissingFiles() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("env-preview-thumbnail-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let file = root.appendingPathComponent("preview.jpg")
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: file)

        let directory = root.appendingPathComponent("preview-directory.jpg", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let symlink = root.appendingPathComponent("preview-link.jpg")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: file)

        #expect(EnvironmentPreviewRowPolicy.isReadableThumbnailFile(file))
        #expect(!EnvironmentPreviewRowPolicy.isReadableThumbnailFile(directory))
        #expect(!EnvironmentPreviewRowPolicy.isReadableThumbnailFile(symlink))
        #expect(!EnvironmentPreviewRowPolicy.isReadableThumbnailFile(root.appendingPathComponent("missing.jpg")))
    }

    @Test
    func thumbnailDecodePolicyUsesToneMappedLDRPreviewOutput() {
        #expect(EnvironmentThumbnailDecodePolicy.shouldAllowFloatForPreview == false)
    }

    @Test
    func thumbnailDecodePolicyRecognizesCompleteJPEGFiles() {
        #expect(EnvironmentThumbnailDecodePolicy.looksLikeCompleteJPEG(
            header: Data([0xFF, 0xD8, 0xFF, 0xE0]),
            trailer: Data([0xFF, 0xD9]),
            fileSize: 4
        ))
        #expect(EnvironmentThumbnailDecodePolicy.looksLikeCompleteJPEG(
            header: Data([0xFF, 0xD8, 0xFF, 0xE0]),
            trailer: Data([0x00, 0x00]),
            fileSize: 4
        ) == false)
        #expect(EnvironmentThumbnailDecodePolicy.looksLikeCompleteJPEG(
            header: Data([0x89, 0x50, 0x4E, 0x47]),
            trailer: Data([0xFF, 0xD9]),
            fileSize: 4
        ) == false)
    }

    @Test
    func environmentPreviewGridCellsDoNotStretchBeyondCardWidth() throws {

        #expect(EnvironmentPreviewLayoutPolicy.cardWidth == 260)
        #expect(EnvironmentPreviewLayoutPolicy.cardHeight == 144)
        #expect(EnvironmentPreviewLayoutPolicy.gridSpacing == 14)
        #expect(EnvironmentPreviewLayoutPolicy.maximumCenteredColumns == 4)
        #expect(EnvironmentPreviewLayoutPolicy.contentSpacing == 18)
        #expect(EnvironmentPreviewLayoutPolicy.contentHorizontalPadding == 24)
        #expect(EnvironmentPreviewLayoutPolicy.contentTopPadding == 24)
        #expect(EnvironmentPreviewLayoutPolicy.bottomContentPadding == 88)
        #expect(EnvironmentPreviewLayoutPolicy.gridContentMaxWidth(itemCount: 1) == 260)
        #expect(EnvironmentPreviewLayoutPolicy.gridContentMaxWidth(itemCount: 4) == 1_082)
        #expect(EnvironmentPreviewLayoutPolicy.gridContentMaxWidth(itemCount: 8) == 1_082)
        #expect(EnvironmentPreviewLayoutPolicy.pickerMinWidth == 720)
        #expect(EnvironmentPreviewLayoutPolicy.pickerPreferredWidth == 1_180)
        #expect(EnvironmentPreviewLayoutPolicy.pickerMinHeight == 620)
        #expect(EnvironmentPreviewLayoutPolicy.headerTitleMaxWidth == 880)
        #expect(EnvironmentPreviewLayoutPolicy.pickerMinWidth <= 980)
        #expect(EnvironmentPreviewLayoutPolicy.pickerPreferredWidth >= EnvironmentPreviewLayoutPolicy.gridContentMaxWidth(itemCount: 3))
        #expect(
            EnvironmentPreviewLayoutPolicy.gridContentMaxWidth(itemCount: 4) +
                (EnvironmentPreviewLayoutPolicy.contentHorizontalPadding * 2) <=
                EnvironmentPreviewLayoutPolicy.pickerPreferredWidth
        )
    }

    private func contents(of relativePath: String) throws -> String {
        let absolutePath = repoRootURL().appendingPathComponent(relativePath).path
        return try String(contentsOfFile: absolutePath, encoding: .utf8)
    }

    private func section(from startToken: String, to endToken: String, in source: String) throws -> String {
        let start = try #require(source.range(of: startToken))
        let end = try #require(source.range(of: endToken, range: start.upperBound..<source.endIndex))
        return String(source[start.lowerBound..<end.lowerBound])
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
#endif
