#if os(visionOS)
import Foundation
import RealityKit
import Testing
@testable import VPStudio

@Suite("Environment Immersive Coverage")
struct EnvironmentImmersiveCoverageTests {
    @MainActor @Test
    func customCaptionsFollowTheFittedPictureNotTheAuthoredMeshAxes() throws {
        // Lakeside Cabin exports its screen in XZ, with zero local Y extent.
        // Use the upright fitted face, including its world scale and any tilt.
        for tilt: Float in [0, 0.25] {
            let rotation = simd_quatf(angle: tilt, axis: [1, 0, 0])
            let up = rotation.act([0, 1, 0])
            let face = try #require(RoomScreenPicture.placement(center: [0, 1.666, -4],
                halfWidth: [1.92, 0, 0], halfHeight: -up * 1.08, eye: [0, 1.6, 0], aspect: nil))
            let picture = Entity()
            picture.position = face.center
            picture.orientation = face.orientation
            let panel = Entity()
            CustomEnvironmentView.placeSubtitlePanel(panel, on: picture, height: face.size.y)
            let normal = rotation.act(SIMD3<Float>(0, 0, 1))
            let anchor = face.center - up * (1.08 + 0.15)
            #expect(simd_distance(panel.position, anchor + normal * RoomScreenPicture.lift) < 0.0001)
            #expect(simd_distance(panel.orientation.act([0, 1, 0]), up) < 0.0001)
            #expect(simd_distance(panel.orientation.act([0, 0, 1]), rotation.act([0, 0, 1])) < 0.0001)
        }
    }

    @Test
    func screenSizePresetCoversDimensionsCycleAndSubtitleOffsets() {
        #expect(ScreenSizePreset.personal.rawValue == "Personal")
        #expect(ScreenSizePreset.personal.width == 6)
        #expect(ScreenSizePreset.personal.height == 3.375)
        #expect(ScreenSizePreset.personal.distance == 10)

        #expect(ScreenSizePreset.cinema.rawValue == "Cinema")
        #expect(ScreenSizePreset.cinema.width == 10)
        #expect(ScreenSizePreset.cinema.height == 5.625)
        #expect(ScreenSizePreset.cinema.distance == 20)

        #expect(ScreenSizePreset.imax.rawValue == "IMAX")
        #expect(ScreenSizePreset.imax.width == 16)
        #expect(ScreenSizePreset.imax.height == 9)
        #expect(ScreenSizePreset.imax.distance == 35)

        #expect(ScreenSizePreset.personal.next == .cinema)
        #expect(ScreenSizePreset.cinema.next == .imax)
        #expect(ScreenSizePreset.imax.next == .personal)

        #expect(ScreenSizePreset.personal.subtitleVerticalOffset > 0)
        #expect(ScreenSizePreset.cinema.subtitleMaxWidth > ScreenSizePreset.personal.subtitleMaxWidth)
        #expect(ScreenSizePreset.imax.subtitleFontSize >= ScreenSizePreset.cinema.subtitleFontSize)
    }

    @Test
    func hdriSkyboxSourceRetainsFallbackLoadingAndLifecycleBranches() throws {
        let source = try sourceContents(of: "VPStudio/Views/Immersive/HDRISkyboxEnvironment.swift")

        #expect(source.contains("placeholder.name = \"hdri-placeholder\""))
        #expect(source.contains("screen.name = \"cinema-screen\""))
        #expect(source.contains("tapCatcher.name = \"tap-catcher\""))
        #expect(source.contains("renderState.tapCatcher = tapCatcher"))
        #expect(source.contains("updateTapCatcher(tapCatcher, for: screen"))
        #expect(source.contains("let screenPosition = screen.position(relativeTo: nil)"))
        #expect(source.contains("let screenOrientation = screen.orientation(relativeTo: nil)"))
        #expect(source.contains("screenOrientation: screenOrientation"))
        #expect(!source.contains("ShapeResource.generateBox(size: [200, 200, 0.5])"))
        #expect(!source.contains("tapCatcher.position = SIMD3<Float>(0, 0, -5)"))
        #expect(source.contains("anchor.name = \"controls-anchor\""))
        #expect(!source.contains("HDRISkyboxFailureCopy.noEnvironmentSelected"))
        #expect(containsIgnoringWhitespace(
            source,
            """
            guard let asset = appState.selectedEnvironmentAsset else {
                renderState.cancelEnvironmentLoad()
                logger.warning("No selectedEnvironmentAsset; using plain immersive screen")
                setLoadingState(.loaded)
                return
            }
            """
        ))
        #expect(source.contains("HDRISkyboxFailureCopy.missingEnvironmentFile"))
        #expect(source.contains("assetAccess(for: asset)"))
        #expect(source.contains("PlayerImmersiveTransitionPolicy.temporarilyUnavailableWhilePlaying"))
        #expect(source.contains("setLoadingState(.failed(HDRISkyboxFailureCopy.decodeFailure))"))
        #expect(source.contains("setLoadingState(.failed(HDRISkyboxFailureCopy.resourceFailure))"))
        #expect(source.contains("Text(\"Exit Environment\")"))
        #expect(!source.contains("Text(\"Close\")"))
        #expect(source.contains("HDRI environment resource creation failed"))
        #expect(source.contains("IndexerLogSanitizer.redactedErrorMessage(error)"))
        #expect(!source.contains("HDRI environment resource creation failed: \\(error.localizedDescription"))
        #expect(!source.contains("setLoadingState(.failed(error.localizedDescription))"))
        #expect(source.contains("TextureResource("))
        #expect(containsIgnoringWhitespace(
            source,
            """
            EnvironmentResource(
                equirectangular: decodedImages.imageBasedLighting
            )
            """
        ))
        #expect(!source.contains("loadingPanel.removeFromParent()"))
        #expect(source.contains("appState.immersiveSpaceDidAppear(.hdriSkybox)"))
        #expect(source.contains("appState.retireImmersiveSpace(appearance: immersiveAppearance)"))
        #expect(source.contains("renderState.reset()"))
        #expect(source.contains("var hdriLoadTask: Task<HDRISkyboxDecodedImages?, Never>?"))
        #expect(source.contains("func beginEnvironmentLoad(assetID: String) -> UUID"))
        #expect(source.contains("func isCurrentEnvironmentLoad(_ loadID: UUID, assetID: String) -> Bool"))
        #expect(source.contains("hdriLoadTask?.cancel()"))
        #expect(source.contains("renderState.setHDRILoadTask(hdriLoadTask, for: environmentLoadID)"))
        #expect(source.contains("guard renderState.isCurrentEnvironmentLoad(environmentLoadID, assetID: asset.id) else { return }"))
        #expect(source.contains("kCGImageSourceCreateThumbnailFromImageAlways: true"))
        #expect(source.contains("EnvironmentPanoramaResourcePolicy.permitsDecodedImage("))
        #expect(source.contains("maximumDimension: HDRISkyboxImagePolicy.maximumIBLDimension"))
        #expect(source.contains("equirectangular: decodedImages.imageBasedLighting"))
        #expect(!source.contains("CGImageSourceCreateImageAtIndex(source, 0"))
        #expect(source.contains("@MainActor\n    private func setLoadingState(_ state: LoadingState)"))
        #expect(!source.contains("Task { @MainActor in\n            loadingState = state"))
    }

    @Test
    func hdriSkyboxFailureCopyExplainsPlainScreenFallback() {
        for message in [
            HDRISkyboxFailureCopy.missingEnvironmentFile,
            HDRISkyboxFailureCopy.decodeFailure,
            HDRISkyboxFailureCopy.resourceFailure,
        ] {
            #expect(message.contains("Playing on a plain screen."))
        }
    }

    @Test
    func hdriSkyboxCrossfadesLoadedSkyOverPlaceholder() throws {
        let source = try sourceContents(of: "VPStudio/Views/Immersive/HDRISkyboxEnvironment.swift")

        #expect(HDRISkyboxTransitionPolicy.fadeStepCount == 8)
        #expect(HDRISkyboxTransitionPolicy.fadeStepDelayNanoseconds > 0)
        #expect(HDRISkyboxTransitionPolicy.fadeProgress(step: 0) == 0)
        #expect(HDRISkyboxTransitionPolicy.fadeProgress(step: HDRISkyboxTransitionPolicy.fadeStepCount) == 1)
        #expect(HDRISkyboxTransitionPolicy.fadeProgress(step: HDRISkyboxTransitionPolicy.fadeStepCount + 1) == 1)

        // Finding 4: on visionOS 27 an OpacityComponent on an opaque closed
        // sphere renders it transparent, so the sky/placeholder spheres must no
        // longer carry OpacityComponent. The crossfade now dissolves only the
        // inner placeholder shell via its own material alpha.
        #expect(!source.contains("placeholder.components[OpacityComponent.self] = OpacityComponent(opacity: 1.0)"))
        #expect(!source.contains("skyEntity.components[OpacityComponent.self] = OpacityComponent(opacity: 0.0)"))
        #expect(source.contains("await crossfadeSkybox("))
        #expect(source.contains("private func crossfadeSkybox("))
        #expect(source.contains("guard !accessibilityReduceMotion else"))
        #expect(source.contains("applyPlaceholderOpacity(placeholder, max(0, 1 - progress))"))
        #expect(source.contains("private func applyPlaceholderOpacity(_ placeholder: ModelEntity, _ opacity: Float)"))
        #expect(source.contains("placeholder.removeFromParent()"))
    }

    @Test
    func customEnvironmentSourceRetainsFallbackScreenAndScreenDiscoveryBranches() throws {
        let source = try sourceContents(of: "VPStudio/Views/Immersive/CustomEnvironmentView.swift")

        #expect(source.contains("guard let selected = appState.selectedEnvironmentAsset else"))
        #expect(source.contains("func beginEnvironmentLoad(assetID: String) -> UUID"))
        #expect(source.contains("func isCurrentEnvironmentLoad(_ loadID: UUID, assetID: String) -> Bool"))
        #expect(source.contains("func cancelEnvironmentLoad()"))
        #expect(source.contains("let environmentLoadID = renderState.beginEnvironmentLoad(assetID: selected.id)"))
        #expect(source.contains("guard renderState.isCurrentEnvironmentLoad(environmentLoadID, assetID: selected.id) else { return }"))
        #expect(source.contains("renderState.cancelEnvironmentLoad()"))
        #expect(source.contains("lastMaterialSourceID = nil"))
        #expect(!source.contains("private func isCurrentSelection(_ assetID: String) -> Bool"))
        #expect(!source.contains("CustomEnvironmentFailureCopy.noEnvironmentSelected"))
        #expect(source.contains("private func attachSubtitlePanelIfNeeded("))
        #expect(source.contains("to content: inout RealityViewContent"))
        #expect(source.contains("private func attachOrUpdateSubtitlePanel("))
        #expect(source.contains("if subtitlePanel.parent == nil"))
        #expect(source.contains("attachOrUpdateSubtitlePanel(subEnt, to: &content)"))
        #expect(containsIgnoringWhitespace(
            source,
            """
            guard let selected = appState.selectedEnvironmentAsset else {
                renderState.cancelEnvironmentLoad()
                logger.warning("No selectedEnvironmentAsset — space opened prematurely?")
                let fallbackScreen = makeFallbackScreen()
                content.add(fallbackScreen)
                renderState.cinemaScreen = fallbackScreen
                attachSubtitlePanelIfNeeded(from: attachments, to: &content)
                setLoadingState(.loaded)
                return
            }
            """
        ))
        #expect(containsIgnoringWhitespace(
            source,
            """
            let access = await appState.environmentCatalogManager.assetAccess(for: selected)
            guard let url = access.url else {
                guard renderState.isCurrentEnvironmentLoad(environmentLoadID, assetID: selected.id) else { return }
                logger.warning("Environment file could not be read; keeping the plain screen.")
                let fallbackScreen = makeFallbackScreen()
                content.add(fallbackScreen)
                renderState.cinemaScreen = fallbackScreen
                attachSubtitlePanelIfNeeded(from: attachments, to: &content)
                setLoadingState(.failed(access == .temporarilyUnavailable
                    ? PlayerImmersiveTransitionPolicy.temporarilyUnavailableWhilePlaying
                    : CustomEnvironmentFailureCopy.missingEnvironmentFile))
                return
            }
            """
        ))
        #expect(source.contains("attachSubtitlePanelIfNeeded(from: attachments, to: &content)\n\n        } update:"))
        #expect(source.contains("if let subEnt = attachments.entity(for: \"immersiveSubtitle\")"))
        #expect(source.contains("CustomEnvironmentFailureCopy.missingEnvironmentFile"))
        #expect(!source.contains("CustomEnvironmentFailureCopy.missingScreenSurface"))
        #expect(source.contains("CustomEnvironmentScreenFallbackPolicy.decision("))
        #expect(source.contains("CustomEnvironmentScreenFallbackPolicy.missingScreenLogSuffix"))
        #expect(source.contains("let screenPosition = screen.position(relativeTo: nil)"))
        #expect(source.contains("screen.orientation(relativeTo: nil)"))
        #expect(source.contains("screenOrientation: screenOrientation"))
        #expect(source.contains("setLoadingState(.failed(CustomEnvironmentFailureCopy.resourceFailure))"))
        #expect(source.contains("IndexerLogSanitizer.redactedErrorMessage(error)"))
        #expect(!source.contains("Entity(contentsOf:) failed — \\(error.localizedDescription"))
        #expect(source.contains("Text(\"Exit Environment\")"))
        #expect(!source.contains("Showing a fallback screen."))
        #expect(source.contains("@MainActor\n    private func setLoadingState(_ state: LoadingState)"))
        #expect(!source.contains("Task { @MainActor in\n            loadingState = state"))
        #expect(source.contains("CustomEnvironmentEntityTraversal.findScreenEntity(in: root)"))
        #expect(source.contains("case .budgetExceeded:"))
        #expect(source.contains("hierarchy exceeded the safe traversal budget"))
        #expect(!source.contains("findExplicitlyNamedScreenEntity"))
        #expect(!source.contains("bestInheritedScreenCandidate"))
        #expect(!source.contains("keywords.contains(where: { lowerName.containsStandaloneToken($0) })"))
        #expect(source.contains("screen.name = \"custom-fallback-screen\""))
        #expect(!source.contains("loadingPanel.removeFromParent()"))
        #expect(source.contains("showsScreenSizeControl: false"))
        #expect(source.contains("appState.immersiveSpaceDidAppear(.customEnvironment)"))
        #expect(source.contains("appState.retireImmersiveSpace(appearance: immersiveAppearance)"))
    }

    @Test
    func customEnvironmentFailureCopyExplainsPlainScreenFallback() {
        for message in [
            CustomEnvironmentFailureCopy.missingEnvironmentFile,
            CustomEnvironmentFailureCopy.resourceFailure,
        ] {
            #expect(message.contains("Playing on a plain screen."))
            #expect(!message.contains("fallback screen"))
        }
    }

    @Test
    @MainActor
    func entityTraversalAcceptsLegitimateNamedScreenAndRejectsDeepOrWideGraphs() {
        let limits = CustomEnvironmentTraversalLimits(
            maximumEntityCount: 8,
            maximumDepth: 3,
            maximumCandidateEvaluations: 2
        )

        let legitimateRoot = Entity()
        let transformGroup = Entity()
        let namedScreen = ModelEntity()
        namedScreen.name = "MovieScreen"
        legitimateRoot.addChild(transformGroup)
        transformGroup.addChild(namedScreen)

        let legitimate = CustomEnvironmentEntityTraversal.findScreenEntity(
            in: legitimateRoot,
            limits: limits
        )
        #expect(legitimate.termination == .completed)
        #expect(legitimate.entity === namedScreen)

        let deepRoot = Entity()
        var cursor = deepRoot
        for _ in 0..<4 {
            let child = Entity()
            cursor.addChild(child)
            cursor = child
        }
        let deep = CustomEnvironmentEntityTraversal.findScreenEntity(
            in: deepRoot,
            limits: limits
        )
        #expect(deep.termination == .budgetExceeded)
        #expect(deep.entity == nil)

        let wideRoot = Entity()
        for _ in 0..<8 {
            wideRoot.addChild(Entity())
        }
        let wide = CustomEnvironmentEntityTraversal.findScreenEntity(
            in: wideRoot,
            limits: limits
        )
        #expect(wide.termination == .budgetExceeded)
        #expect(wide.entity == nil)
    }

    @Test
    func immersiveEnvironmentsResetControlAutoDismissForEveryControlNotification() throws {
        let hdriSource = try sourceContents(of: "VPStudio/Views/Immersive/HDRISkyboxEnvironment.swift")
        let customSource = try sourceContents(of: "VPStudio/Views/Immersive/CustomEnvironmentView.swift")
        let cinemaSource = try sourceContents(of: "VPStudio/Views/Immersive/Cinema/CinemaImmersiveContent.swift")
        let controlsPolicySource = try sourceContents(of: "VPStudio/Views/Immersive/ImmersiveControlsPolicy.swift")

        for notificationName in [
            ".immersiveControlTogglePlayPause",
            ".immersiveControlSeekBack",
            ".immersiveControlSeekForward",
            ".immersiveControlSeekToTime",
            ".immersiveControlPreviousChapter",
            ".immersiveControlNextChapter",
            ".immersiveControlCycleRate",
            ".immersiveControlToggleSubtitles",
            ".immersiveControlToggleAudio",
            ".immersiveControlRequestEnvironmentSwitch"
        ] {
            #expect(controlsPolicySource.contains(notificationName), "Shared activity modifier should observe \(notificationName)")
        }

        for source in [hdriSource, customSource, cinemaSource] {
            #expect(source.contains(".onImmersiveControlActivity"))
        }

        #expect(controlsPolicySource.contains("Publishers.MergeMany"))
        #expect(controlsPolicySource.contains("content.onReceive(publisher)"))
        #expect(controlsPolicySource.contains("action()"))
        #expect(hdriSource.contains("cycleScreenSize()"))
        #expect(customSource.contains("// Custom USDZ environments have a fixed screen mesh"))
        // Derived per-environment now: a scrub in flight extends the delay
        // instead of blocking dismissal, which was circular (the guard prevented
        // the very thing that cleared it).
        for source in [hdriSource, customSource, cinemaSource] {
            #expect(source.contains("ImmersiveControlsPolicy.autoDismissDelay("))
            #expect(source.contains("isScrubbing: isScrubbingImmersiveControls"))
        }
        #expect(hdriSource.contains("headTracker.isIdle = true"))
        #expect(customSource.contains("headTracker.isIdle = true"))
        #expect(cinemaSource.contains("headTracker.isIdle = true"))
    }

    @Test
    func cinemaImmersiveMaterialLogsRedactRawErrorDescriptions() throws {
        let source = try sourceContents(of: "VPStudio/Views/Immersive/Cinema/CinemaImmersiveContent.swift")

        #expect(source.contains("IndexerLogSanitizer.redactedErrorMessage(error)"))
        #expect(!source.contains("VideoMaterial creation failed: \\(error.localizedDescription"))
    }
}

private func sourceContents(of relativePath: String) throws -> String {
    let root = TestSourceTree.url(#filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    return try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
}

private func containsIgnoringWhitespace(_ source: String, _ snippet: String) -> Bool {
    normalizedWhitespace(source).contains(normalizedWhitespace(snippet))
}

private func normalizedWhitespace(_ source: String) -> String {
    source
        .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
}
#endif
