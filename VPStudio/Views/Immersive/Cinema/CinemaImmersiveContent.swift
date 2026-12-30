#if os(visionOS)
import SwiftUI
import RealityKit
import RealityKitContent
import simd
import AVFoundation
import os

private let logger = Logger(subsystem: "com.vpstudio", category: "CinemaImmersiveContent")

extension VPPlayerEngine {
    var pausedInCinema: Bool {
        !isPlaybackRequested && !hasPlaybackEnded && (playbackState == .playing || playbackState == .buffering)
    }
}

final class CinemaSceneEntities {
    var screenBackplateEntity: ModelEntity?
    var screenEntity: ModelEntity?
    var videoDock: Entity?
    var screenFrameEntities: [ModelEntity] = []
    var backdropEntity: ModelEntity?
    var floorEntity: ModelEntity?
    var matteFloor: RealityKit.Material?
    var reflectiveFloor: ShaderGraphMaterial?
    private var showingReflection = false
    var rearWallEntity: ModelEntity?
    var leftWallEntity: ModelEntity?
    var rightWallEntity: ModelEntity?
    var ceilingEntity: ModelEntity?
    var auditorium: AsterCinema?
    var auditoriumTask: Task<Void, Never>?
    var preshowTicket: CinemaPreshow.Ticket?
    var directionalLight: Entity?
    var pointLight: Entity?
    var rootEntity: Entity?
    var roomEntity: Entity?
    var lastRoomLayout: CinemaImmersivePlacementPolicy.RoomLayout?
    var controlsAnchor: Entity?
    var tapCatcher: Entity?
    /// Accessibility activation of the tap catcher (journey J29).
    var tapCatcherActivation: EventSubscription?
    var subtitleEntity: Entity?
    var autoDismissTask: Task<Void, Never>?

    var lastScreenSize: CGSize = .zero
    var pictureSurface: RoomPictureSurface?
    var lastWallPose: (position: SIMD3<Float>, target: SIMD3<Float>, size: CGSize)?
    var lastEnvironmentDarkness: Double = -1
    var lastAmbientLighting: Double = -1
    /// Whether the backdrop was shown on the previous update. Paired with
    /// `lastEnvironmentDarkness` to suppress rebuilding the backdrop material
    /// every frame — it only changes when visibility or darkness changes.
    var lastBackdropVisible: Bool?
    var lastMaterialSourceID: ObjectIdentifier?
    /// Cached tap-catcher collision shape + the screen size it was generated for.
    /// Regenerated only when the screen size changes; per-update is reposition-only.
    var tapCatcherShape: ShapeResource?
    var lastTapCatcherSize: CGSize = .zero
    var didAnchorScreenToHead = false
    private var usesFixedHeadPlacement = false
    private var fixedHeadTransform: simd_float4x4?
    private var controlsEye: SIMD3<Float>?
    private var placedControls = false
    private var controlsSeat: AsterSeat?
    #if DEBUG && targetEnvironment(simulator)
    var reportedControlsAttachment = false
    #endif

    /// Where the controls take the eyes to be: read each time they are revealed, then kept while
    /// they show and fade. Somebody who has sat down lower since the room opened gets them under
    /// the picture as they see it now; controls that follow the head swim in front of the film.
    /// Without tracking they take the eyes of the entry, like the picture. Another seat moves them
    /// anyway, so it reads the eyes again: from the old ones they could cover the subtitles.
    @MainActor
    func eyeForControls(isShowing: Bool, seat: AsterSeat? = nil, present: () -> SIMD3<Float>?, entry: SIMD3<Float>) -> SIMD3<Float> {
        if isShowing, !placedControls || controlsSeat != seat {
            controlsEye = present()
            controlsSeat = seat
        }
        placedControls = isShowing
        return controlsEye ?? entry
    }

    /// A film docked in Apple's player keeps the pose the room opened with, or the fallback if there was none in
    /// time: the dock never jumps while the system animates into it. `nil` follows the tracker.
    @MainActor
    func holdPlacement(_ tracker: HeadTracker?) {
        usesFixedHeadPlacement = tracker != nil
        fixedHeadTransform = tracker?.entryTransform
    }

    /// The pose the cinema is laid out from.
    @MainActor
    func placement(for tracker: HeadTracker) -> simd_float4x4? {
        usesFixedHeadPlacement ? fixedHeadTransform : tracker.entryTransform
    }

    @MainActor
    func hideLoadingShell() {
        // The baked apron covers the same height as the fallback floor.
        // Leave the dock, controls, screen and outer blackout sphere alone.
        for surface in [rearWallEntity, leftWallEntity, rightWallEntity, ceilingEntity, floorEntity] {
            surface?.isEnabled = false
        }
    }

    @MainActor
    func applyPresentation(_ presentation: CinemaPresentation, screenSize: CGSize, reflections: Bool = true) {
        // AVKit owns the picture and picture-wide tap target in native mode,
        // not the separate room controls attachment below the picture.
        let showMovie = presentation == .appPicture
        screenEntity?.isEnabled = showMovie
        screenBackplateEntity?.isEnabled = showMovie
        for frame in screenFrameEntities { frame.isEnabled = showMovie }
        tapCatcher?.isEnabled = showMovie
        subtitleEntity?.isEnabled = showMovie
        controlsAnchor?.isEnabled = presentation != .preview
        // Keep controls available during a source change, without projecting
        // a placeholder or publishing a dock for a movie that isn't ready.
        let canDock = showMovie || presentation == .systemPicture
        videoDock?.isEnabled = canDock
        let reflected = reflections && presentation == .systemPicture
        if let auditorium {
            auditorium.reflectMovie(reflected, using: reflectiveFloor)
            auditorium.project(reflected ? AsterBounce(picture: screenSize) : nil)
        } else if reflected != showingReflection {
            if reflected, let reflectiveFloor {
                floorEntity?.model?.materials = [reflectiveFloor]
                showingReflection = true
            } else if !reflected, let matteFloor {
                floorEntity?.model?.materials = [matteFloor]
                showingReflection = false
            }
        }
        guard canDock else { return }
        if let dock = videoDock, let screen = screenEntity {
            ImmersiveVideoDock.update(dock, screen: screen, width: Float(screenSize.width),
                                     height: Float(screenSize.height), placementAnchor: dock.parent)
        }
    }

    @MainActor
    func resetInteractionState() {
        auditorium?.stopFade()
        auditoriumTask?.cancel()
        auditoriumTask = nil
        matteFloor = nil
        reflectiveFloor = nil
        showingReflection = false
        autoDismissTask?.cancel()
        autoDismissTask = nil
        controlsAnchor = nil
        #if DEBUG && targetEnvironment(simulator)
        reportedControlsAttachment = false
        #endif
        tapCatcher = nil
        // Dropped alongside the other cached entities: retaining it would leave
        // the next `update:` pass repositioning a detached entity from the
        // previous visit to the space instead of the new attachment.
        subtitleEntity = nil
        // Keep the shape cache in lockstep with the entity it dresses: a future
        // tap-catcher recreated after this reset must get a fresh CollisionComponent.
        tapCatcherShape = nil
        lastTapCatcherSize = .zero
    }
}

/// The same subtitle size setting should subtend the same angle in each
/// row. `RoomPictureSurface.placeRibbon` draws the text on the picture, at the
/// picture's own distance: eyes that read a line and look back at the film do
/// not have to refocus. From inside the picture's lower edge the line passes
/// over the headrests of every row.
struct AsterCaptionLayout {
    private static let pointsPerDepth = CGFloat(AsterSeat(.default).distance) * ScreenSizePreset.subtitlePointsPerMetre
    // Room for two lines at 200% or four at 100%. A taller stack scales as
    // one unit.
    private static let heightPerDepth: CGFloat = 0.16

    let maxWidth: CGFloat
    private let distance: CGFloat

    init(seat: AsterSeat, picture: CGSize) {
        distance = CGFloat(seat.distance)
        let referenceWidth = picture.width * CGFloat(AsterSeat(.default).distance) / distance
        // A portrait movie shouldn't force one or two words per line, nor
        // should a front-row scope title require looking from wall to wall.
        maxWidth = min(1_800, max(1_400, ScreenSizePreset.subtitleMaxWidth(forScreenWidthMetres: referenceWidth)))
    }

    /// The text's scale on the picture.
    func scale(metresPerPoint: CGFloat, ribbonHeight: CGFloat) -> Float {
        guard metresPerPoint.isNormal, metresPerPoint > 0 else { return 1 }
        let points = ribbonHeight.isFinite ? max(0, ribbonHeight) : 0
        let scale = Float(distance / (metresPerPoint * max(Self.pointsPerDepth, points / Self.heightPerDepth)))
        return scale.isNormal && scale > 0 ? scale : 1
    }
}

enum CinemaImmersivePlacementPolicy {
    static let fallbackEyeHeight: Float = 1.55
    static let backdropRadius: Float = 26
    static let floorWidth: Float = 18
    static let floorDepth: Float = 18
    static let wallWidth: Float = 18
    static let wallHeight: Float = 7
    static let ceilingHeight: Float = 4.4
    static let sideWallDepth: Float = 18
    static let sideWallThickness: Float = 0.04
    static let floorYOffset: Float = -1.45
    static let rearWallZOffset: Float = -8.5
    static let sideWallXOffset: Float = 9
    static let frameThickness: Float = 0.08
    static let frameDepth: Float = 0.06
    static let screenBackplatePadding: Float = 0.18
    static let screenForwardOffset: Float = 0.012
    static let seatingRows = AsterSeat.rowCount
    static let seatsPerRow = AsterSeat.seatsPerRow
    private static let screenClearance: Float = 0.35

    struct RoomLayout: Equatable {
        let eye: SIMD3<Float>
        let forward: SIMD3<Float>
        let lower: SIMD3<Float>
        let upper: SIMD3<Float>
        let seat: SIMD3<Float>

        var orientation: simd_quatf {
            let up = SIMD3<Float>(0, 1, 0)
            let right = simd_cross(forward, up)
            return simd_quatf(simd_float3x3(columns: (right, up, -forward)))
        }
        var size: SIMD3<Float> { upper - lower }
        var center: SIMD3<Float> { (upper + lower) / 2 }
    }

    static func roomLayout(
        headTransform: simd_float4x4?, screenPosition: SIMD3<Float>, screenOrientation: simd_quatf,
        screenSize: CGSize, seatOffset: SIMD3<Double>
    ) -> RoomLayout {
        let eye = eyePosition(headTransform)
        let forward = headTransform.map { safeHorizontalForward(from: $0.columns.2) } ?? [0, 0, -1]
        let right = simd_cross(forward, SIMD3<Float>(0, 1, 0))
        func inRoom(_ direction: SIMD3<Float>) -> SIMD3<Float> {
            [simd_dot(direction, right), direction.y, -simd_dot(direction, forward)]
        }

        // Cover the tilted picture and its frame, not just the screen centre.
        let center = inRoom(screenPosition - eye)
        let x = inRoom(screenOrientation.act([1, 0, 0]))
        let y = inRoom(screenOrientation.act([0, 1, 0]))
        let padding = max(screenBackplatePadding / 2, frameThickness) + screenClearance
        let halfWidth = Float(screenSize.width) / 2 + padding
        let halfHeight = Float(screenSize.height) / 2 + padding
        let extent = simd_abs(x) * halfWidth + simd_abs(y) * halfHeight
        let minScreen = center - extent
        let maxScreen = center + extent
        let seat = SIMD3<Float>(seatOffset)
        let side = max(sideWallXOffset, seat.x - minScreen.x, maxScreen.x - seat.x)
        let floor = min(floorHeight(headTransform: headTransform, seatOffsetY: seatOffset.y) - eye.y,
                        minScreen.y, -0.25)
        let ceiling = max(ceilingHeight - fallbackEyeHeight + seat.y, maxScreen.y, 0.25)
        let far = min(seat.z - floorDepth / 2, minScreen.z, center.z + rearWallZOffset)
        let near = max(seat.z + floorDepth / 2, maxScreen.z)
        return RoomLayout(eye: eye, forward: forward, lower: [seat.x - side, floor, far],
                          upper: [seat.x + side, ceiling, near], seat: seat)
    }

    static func floorHeight(headTransform: simd_float4x4?, seatOffsetY: Double) -> Float {
        let eyeHeight = headTransform?.columns.3.y ?? fallbackEyeHeight
        // The screen uses world-space head height. Its reflecting floor must use
        // that same origin, rather than ending up 1.45m below the physical floor.
        return eyeHeight + floorYOffset + Float(seatOffsetY)
    }

    struct NativeRoomControlsPlacement {
        let position: SIMD3<Float>
        let scale: Float
        /// The scale before fitting to the view; nil when no fitting applied.
        var naturalScale: Float? = nil

        /// How far fitting shrank the panel (1 = not at all).
        var fittedFraction: Float {
            guard let naturalScale, naturalScale > 0 else { return 1 }
            return scale / naturalScale
        }
    }

    /// Change Environment narrows to two columns when the space below the picture would shrink it
    /// below this fraction (batch 51, Turn Y).
    static let roomPickerNarrowingFraction: Float = 0.8

    static func roomPickerNeedsTwoColumns(_ placement: NativeRoomControlsPlacement) -> Bool {
        placement.fittedFraction < roomPickerNarrowingFraction
    }

    /// The same lowest row as in every other room.
    static let panelMaximumDrop: Float = RoomControlsPlacement.panelMaximumDrop
    /// In the front row the panel hangs 2 m away, where 35 degrees would reach the floor of the row.
    static let frontRowPanelMaximumDrop: Float = 0.65
    static let nativeRoomControlsSideLimit: Float = 0.97
    /// Between the bottom of the picture and the panel's top line.
    static let panelGap: Float = 0.13
    /// Never smaller type than at the default seat: a point of the panel subtends at least this
    /// slope. The front rows' 760 point deck was drawn a fifth smaller.
    static let panelPointSlope: Float = RoomControlsPlacement.panelPointSlope
    /// A narrow deck in the front rows is drawn larger than that. Where that would leave a page
    /// less than this many points, the panel gives the extra size back.
    static let shortestPanelPoints: Float = 320
    private static let nativeRoomControlsMinimumSideWidth: Float = 0.16
    private static let nativeRoomControlsSideGap: Float = 0.035

    static func panelMaximumDrop(for seat: AsterSeat) -> Float {
        seat.row == 0 ? frontRowPanelMaximumDrop : panelMaximumDrop
    }

    // If the seat choices have to fit beneath the movie, use more columns
    // instead of shrinking a tall menu to fit between the captions and lap.
    static func needsWideDeck(picture: CGSize, seat: AsterSeat) -> Bool {
        let rightEdge = Float(picture.width) / (2 * seat.distance)
        return nativeRoomControlsSideLimit - (rightEdge + nativeRoomControlsSideGap) < nativeRoomControlsMinimumSideWidth
    }

    static func nativeRoomControlsBounds(_ measured: BoundingBox, layout: CGSize) -> BoundingBox {
        let halfWidth = Float(layout.width) / 2
        let halfHeight = Float(layout.height) / 2
        guard halfWidth.isFinite, halfWidth > 0, halfHeight.isFinite, halfHeight > 0 else { return measured }
        // SwiftUI can finish reflow before the replacement attachment bounds
        // arrive. Keep the entity origin but use the current layout's extent.
        let center = measured.center
        return BoundingBox(min: [center.x - halfWidth, center.y - halfHeight, measured.min.z],
                           max: [center.x + halfWidth, center.y + halfHeight, measured.max.z])
    }

    /// Where the panel hangs before its height is known.
    private struct PanelLine {
        /// The middle of its top edge, from the eyes.
        let top: SIMD3<Float>
        let up: SIMD3<Float>
        let right: SIMD3<Float>
        let forward: SIMD3<Float>
        let scale: Float

        /// How far `point` (from the eyes) is above the lowest allowed sight line.
        func clearance(_ point: SIMD3<Float>, drop: Float) -> Float {
            point.y + max(0, simd_dot(point, forward)) * drop
        }
    }

    private static func panelLine(eye: SIMD3<Float>, screen: SIMD3<Float>, orientation: simd_quatf,
                                  screenSize: CGSize, width: Float, metresPerPoint: Float?, maximumDrop: Float) -> PanelLine? {
        let pictureWidth = Float(screenSize.width)
        let pictureHeight = Float(screenSize.height)
        let up = orientation.act([0, 1, 0])
        let bottomRay = screen - up * (pictureHeight / 2) - eye
        let distance = simd_length(bottomRay)
        guard distance.isFinite, distance > 0, pictureWidth.isFinite, pictureWidth > 0, pictureHeight > 0,
              width.isFinite, width > 0 else { return nil }
        // Start on the ray to the bottom of the picture, then leave a gap in that plane.
        let fraction = min(0.85, min(3.2, max(1.5, distance * 0.38)) / distance)
        let forward = normalizeOrFallback([screen.x - eye.x, 0, screen.z - eye.z], fallback: [0, 0, -1])
        let top = bottomRay * fraction - up * panelGap
        var scale = min(1.18, max(0.70, pictureWidth * fraction * 0.72)) / width
        if let metresPerPoint, metresPerPoint.isFinite, metresPerPoint > 0 {
            let readable = panelPointSlope * simd_dot(top, forward) / metresPerPoint
            let loss = up.y + simd_dot(up, forward) * maximumDrop
            let clearance = top.y + simd_dot(top, forward) * maximumDrop
            if loss > 0, clearance > 0 { scale = min(scale, clearance / loss / (shortestPanelPoints * metresPerPoint)) }
            scale = max(scale, readable)
        }
        guard scale.isFinite, scale > 0 else { return nil }
        return PanelLine(top: top, up: up, right: orientation.act([1, 0, 0]), forward: forward, scale: scale)
    }

    /// The tallest a panel `width` metres wide may be, in metres before scaling, so that its lowest
    /// row stays above the limit when it hangs from the deck's line. It depends on the picture and
    /// the seat only.
    static func roomPanelHeight(eye: SIMD3<Float>, screen: SIMD3<Float>, orientation: simd_quatf, screenSize: CGSize,
                                width: Float, metresPerPoint: Float? = nil, maximumDrop: Float = panelMaximumDrop) -> Float? {
        guard let line = panelLine(eye: eye, screen: screen, orientation: orientation, screenSize: screenSize,
                                   width: width, metresPerPoint: metresPerPoint, maximumDrop: maximumDrop) else { return nil }
        let loss = line.up.y + simd_dot(line.up, line.forward) * maximumDrop
        let clearance = line.clearance(line.top, drop: maximumDrop)
        guard loss > 0, clearance > 0 else { return nil }
        return clearance / loss / line.scale
    }

    /// The deck and every page of it hang from one line below the picture, centred on it, and grow
    /// down: never beside the picture, which sent pages to the edge of the view (owner item 6,
    /// room panels rule). Pages are never taller than `roomPanelHeight`; anything that is (a stale
    /// layout, a recovery card) is fitted under the same line.
    static func nativeRoomControlsPlacement(
        eye: SIMD3<Float>, screen: SIMD3<Float>, orientation: simd_quatf, screenSize: CGSize, bounds: BoundingBox,
        metresPerPoint: Float? = nil, maximumDrop: Float = panelMaximumDrop
    ) -> NativeRoomControlsPlacement? {
        guard bounds.center.x.isFinite, bounds.center.y.isFinite, bounds.min.y.isFinite, bounds.max.y.isFinite,
              let line = panelLine(eye: eye, screen: screen, orientation: orientation, screenSize: screenSize,
                                   width: bounds.extents.x, metresPerPoint: metresPerPoint, maximumDrop: maximumDrop) else { return nil }
        func hung(_ scale: Float, natural: Float? = nil) -> NativeRoomControlsPlacement {
            .init(position: eye + line.top - line.up * (bounds.max.y * scale) - line.right * (bounds.center.x * scale),
                  scale: scale, naturalScale: natural)
        }
        let bottom = line.top - line.up * (bounds.extents.y * line.scale)
        let half = line.right * (bounds.extents.x / 2 * line.scale)
        if min(line.clearance(bottom - half, drop: maximumDrop), line.clearance(bottom + half, drop: maximumDrop)) >= 0 {
            return hung(line.scale)
        }

        // Too tall for the space: fit the whole panel under the same line and inside the view.
        let horizontalRight = simd_cross(line.forward, SIMD3<Float>(0, 1, 0))
        let topDepth = simd_dot(line.top, line.forward)
        let topClearance = line.top.y + topDepth * maximumDrop
        guard topDepth > 0, topClearance > 0 else { return hung(line.scale) }
        var fittedScale = line.scale
        let topX = simd_dot(line.top, horizontalRight)
        func fitting(_ current: Float, clearance: Float, change: Float) -> Float {
            change < 0 ? min(current, clearance * 0.98 / -change) : current
        }
        for x in [bounds.min.x, bounds.max.x] {
            for y in [bounds.min.y, bounds.max.y] {
                let offset = line.right * (x - bounds.center.x) + line.up * (y - bounds.max.y)
                let depthChange = simd_dot(offset, line.forward)
                if depthChange < 0 { fittedScale = min(fittedScale, topDepth * 0.95 / -depthChange) }
                fittedScale = fitting(fittedScale, clearance: topClearance, change: offset.y + depthChange * maximumDrop)
                let offsetX = simd_dot(offset, horizontalRight)
                for sign in [Float(-1), 1] {
                    fittedScale = fitting(fittedScale, clearance: topDepth * nativeRoomControlsSideLimit + sign * topX,
                                          change: depthChange * nativeRoomControlsSideLimit + sign * offsetX)
                }
            }
        }
        guard fittedScale.isFinite, fittedScale > 0 else { return hung(line.scale) }
        return hung(fittedScale, natural: line.scale)
    }

    /// Project the deck onto a parallel plane just in front of the next
    /// headrest. Scaling by the same fraction preserves the angular size
    /// and the sight line to the movie, without moving the movie itself.
    /// The headrest stays where it is when the viewer has `leaned` towards it.
    static func unobstructedControls(
        _ deck: NativeRoomControlsPlacement, seat: AsterSeat, eye: SIMD3<Float>, forward: SIMD3<Float>, leaned: Float = 0
    ) -> NativeRoomControlsPlacement {
        let delta = deck.position - eye
        let depth = simd_dot(delta, forward)
        let clearDepth = max(0.5, AsterSeat.pitch - 0.65 - max(0, leaned))
        guard seat.row > 0, depth > clearDepth else { return deck }
        let fraction = clearDepth / depth
        return .init(position: eye + delta * fraction, scale: deck.scale * fraction)
    }

    static func safeHorizontalForward(from column: SIMD4<Float>) -> SIMD3<Float> {
        let candidate = SIMD3<Float>(-column.x, 0, -column.z)
        let lengthSquared = candidate.x * candidate.x + candidate.y * candidate.y + candidate.z * candidate.z
        guard lengthSquared > .leastNonzeroMagnitude else {
            return SIMD3<Float>(0, 0, -1)
        }
        return candidate / sqrt(lengthSquared)
    }

    static func eyePosition(_ headTransform: simd_float4x4?) -> SIMD3<Float> {
        let origin = headTransform?.columns.3 ?? [0, fallbackEyeHeight, 0, 1]
        return [origin.x, origin.y, origin.z]
    }

    /// Keep the picture vertical against the front wall. The eye and the
    /// horizontal look target differ in height for every tier.
    @MainActor
    static func screenPosition(
        settings: CinemaSettings,
        headTransform: simd_float4x4?
    ) -> (position: SIMD3<Float>, lookAt: SIMD3<Float>) {
        let seat = AsterSeat(settings.activeSeatingPreset)
        let eye = eyePosition(headTransform)
        let forward = headTransform.map { safeHorizontalForward(from: $0.columns.2) } ?? [0, 0, -1]
        let target = eye + SIMD3<Float>(0, AsterSeat.screenCenter.y - seat.eye.y, 0)
        return (target + forward * seat.distance, target)
    }

    static func shouldShowBackdrop(immersionStyleRaw: String, environmentDarkness: Double) -> Bool {
        guard environmentDarkness > 0.05 else { return false }
        // Only Full immersion encloses the viewer, so only Full shows the opaque
        // backdrop sphere. Mixed keeps the physical room visible (no backdrop);
        // Progressive is a portal and deliberately uses no enclosing backdrop so
        // passthrough blends at the portal edge.
        return CinemaImmersionStyle(rawValue: immersionStyleRaw) == .full
    }

    static func backdropOpacity(for environmentDarkness: Double) -> Float {
        Float(min(max(environmentDarkness, 0.18), 1.0))
    }

    private static func normalizeOrFallback(_ value: SIMD3<Float>, fallback: SIMD3<Float>) -> SIMD3<Float> {
        let lengthSquared = simd_length_squared(value)
        guard lengthSquared > .leastNonzeroMagnitude else { return fallback }
        return value / sqrt(lengthSquared)
    }
}

public struct CinemaImmersiveContent: View {
    @Environment(AppState.self) private var appState
    @Environment(VPPlayerEngine.self) private var engine
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @Environment(\.accessibilityDimFlashingLights) private var dimFlashingLights
    @Environment(\.physicalMetrics) private var physicalMetrics
    @Bindable public var settings: CinemaSettings

    @State private var scene = CinemaSceneEntities()
    @State private var headTracker = HeadTracker()
    @State private var backdropStage = RoomSwitchStage()
    @State private var roomControlsLayout: CGSize = .zero
    @State private var roomPanelSpace = RoomPanelSpace()
    @State private var roomAudioSceneID: String?
    /// This room's appearance, so only it retires the space it opened.
    @State private var immersiveAppearance: UInt64?
    @State private var captionRibbonHeight: CGFloat = 0
    @Environment(\.accessibilityVoiceOverEnabled) private var accessibilityVoiceOverEnabled
    @AppStorage(PlayerControlPreferences.storageKey) private var controlPreferencesData = Data()

    private var controlPreferences: PlayerControlPreferences { .decode(controlPreferencesData) }
    @State private var isShowingImmersiveControls = false
    @State private var controlsRevealedAt: TimeInterval = -.infinity
    /// True between `.immersiveControlScrubBegan` and `…ScrubEnded`, so the
    /// panel cannot auto-dismiss mid-drag.
    @State private var isScrubbingImmersiveControls = false
    /// The nominal size is scaled by the scene's viewing-distance preset at render time.
    @State private var subtitleFontSize: Double = SubtitleSettingsPolicy.defaultFontSize

    private var captionLayout: AsterCaptionLayout {
        AsterCaptionLayout(seat: seat, picture: validatedScreenSize)
    }

    private var seat: AsterSeat { AsterSeat(settings.activeSeatingPreset) }
    private var isPreview: Bool { appState.cinemaPresentation == .preview }

    private var pictureSurface: RoomPictureSurface {
        let aspect = RoomScreenPicture.aspect(videoSize: engine.videoSize.width, engine.videoSize.height)
        if !isPreview, aspect == nil, let previous = scene.pictureSurface { return previous }
        return RoomPictureSurface(face: [Float(AsterSeat.maximumWidth), Float(AsterSeat.maximumHeight)],
            aspect: isPreview ? nil : aspect, picture: engine.picturePresentation,
            enabled: appState.cinemaPresentation == .appPicture, depth: seat.distance)
    }

    private var validatedScreenSize: CGSize {
        let size = pictureSurface.size
        return CGSize(width: CGFloat(size.x), height: CGFloat(size.y))
    }

    public init(settings: CinemaSettings) {
        self.settings = settings
    }

    public var body: some View {
        RealityView { content, attachments in
            scene.auditorium?.stopFade()
            scene.auditoriumTask?.cancel()
            scene.lastScreenSize = .zero
            scene.pictureSurface = nil
            scene.lastWallPose = nil
            scene.auditorium = nil
            scene.rootEntity = nil
            if appState.isNativePlayerExpanded {
                // Publish the dock once tracking is ready, not at a fallback
                // pose that jumps halfway through AVKit's docking animation.
                headTracker.start()
                for _ in 0..<60 {
                    if headTracker.initialHeadTransform != nil || !headTracker.isRunning { break }
                    try? await Task.sleep(for: .milliseconds(50))
                    guard !Task.isCancelled else { return }
                }
                scene.holdPlacement(headTracker)
            } else {
                scene.holdPlacement(nil)
            }
            // ---- Screen ----
            let screenSize = validatedScreenSize
            let planeWidth = Float(screenSize.width)
            let planeHeight = Float(screenSize.height)

            let backplateMesh = MeshResource.generateBox(
                width: planeWidth + CinemaImmersivePlacementPolicy.screenBackplatePadding,
                height: planeHeight + CinemaImmersivePlacementPolicy.screenBackplatePadding,
                depth: 0.04
            )
            let screenBackplateEntity = ModelEntity(
                mesh: backplateMesh,
                materials: [Self.makeShellMaterial(red: 0.025, green: 0.028, blue: 0.035, alpha: 1.0)]
            )
            screenBackplateEntity.name = "cinemaScreenBackplate"
            scene.screenBackplateEntity = screenBackplateEntity

            let surface = pictureSurface
            let screenMesh = surface.mesh()
            scene.pictureSurface = surface
            let screenEntity = ModelEntity(mesh: screenMesh, materials: [makeScreenMaterial()])
            screenEntity.name = "cinemaScreen"
            scene.screenEntity = screenEntity
            scene.lastScreenSize = screenSize
            scene.lastMaterialSourceID = currentMaterialSourceID()

            scene.screenFrameEntities = Self.makeScreenFrameEntities(
                width: planeWidth,
                height: planeHeight
            )

            // ---- Visible cinema shell ----
            // The enclosing backdrop is a single inverted (inside-out) closed
            // sphere. On visionOS 27 an OpacityComponent on an opaque closed
            // sphere renders it transparent (revealing its interior), so its
            // darkness is baked into the material's own alpha instead — see
            // `makeBackdropMaterial` and `updateSphere`.
            let backdropMesh = MeshResource.generateSphere(radius: CinemaImmersivePlacementPolicy.backdropRadius)
            let backdropEntity = ModelEntity(mesh: backdropMesh, materials: [Self.makeBackdropMaterial(opacity: 0)])
            backdropEntity.name = "cinemaBackdrop"
            backdropEntity.scale = SIMD3<Float>(-1, 1, 1)
            scene.backdropEntity = backdropEntity

            let floorEntity = ModelEntity(
                mesh: .generatePlane(
                    width: CinemaImmersivePlacementPolicy.floorWidth,
                    depth: CinemaImmersivePlacementPolicy.floorDepth
                ),
                materials: [Self.makeShellMaterial(red: 0.035, green: 0.033, blue: 0.04, alpha: 1.0)]
            )
            floorEntity.name = "cinemaFloor"
            scene.floorEntity = floorEntity
            scene.matteFloor = floorEntity.model?.materials.first

            let rearWallEntity = ModelEntity(
                mesh: .generatePlane(
                    width: CinemaImmersivePlacementPolicy.wallWidth,
                    height: CinemaImmersivePlacementPolicy.wallHeight
                ),
                materials: [Self.makeShellMaterial(red: 0.012, green: 0.014, blue: 0.020, alpha: 1.0)]
            )
            rearWallEntity.name = "cinemaRearWall"
            scene.rearWallEntity = rearWallEntity

            let sideWallMesh = MeshResource.generateBox(
                width: CinemaImmersivePlacementPolicy.sideWallThickness,
                height: CinemaImmersivePlacementPolicy.wallHeight,
                depth: CinemaImmersivePlacementPolicy.sideWallDepth
            )
            let leftWallEntity = ModelEntity(
                mesh: sideWallMesh,
                materials: [Self.makeShellMaterial(red: 0.015, green: 0.019, blue: 0.027, alpha: 1.0)]
            )
            leftWallEntity.name = "cinemaLeftWall"
            scene.leftWallEntity = leftWallEntity

            let rightWallEntity = ModelEntity(
                mesh: sideWallMesh,
                materials: [Self.makeShellMaterial(red: 0.015, green: 0.019, blue: 0.027, alpha: 1.0)]
            )
            rightWallEntity.name = "cinemaRightWall"
            scene.rightWallEntity = rightWallEntity

            let ceilingEntity = ModelEntity(
                mesh: .generateBox(
                    width: CinemaImmersivePlacementPolicy.floorWidth,
                    height: 0.04,
                    depth: CinemaImmersivePlacementPolicy.floorDepth
                ),
                materials: [Self.makeShellMaterial(red: 0.060, green: 0.058, blue: 0.075, alpha: 1.0)]
            )
            ceilingEntity.name = "cinemaCeiling"
            scene.ceilingEntity = ceilingEntity

            scene.lastEnvironmentDarkness = settings.environmentDarkness

            // ---- Directional light ----
            let dirLight = Entity()
            dirLight.name = "directionalLight"
            dirLight.components[DirectionalLightComponent.self] = DirectionalLightComponent(
                color: .white,
                intensity: max(Float(settings.ambientLighting), 0.25)
            )
            dirLight.orientation = simd_quatf(
                angle: Float.pi / 4,
                axis: SIMD3<Float>(1, -1, 0)
            )
            scene.directionalLight = dirLight
            scene.lastAmbientLighting = settings.ambientLighting

            // ---- Point light ----
            let pointLight = Entity()
            pointLight.name = "pointLight"
            pointLight.components[PointLightComponent.self] = PointLightComponent(
                color: .white,
                intensity: max(Float(settings.ambientLighting), 0.25),
                attenuationRadius: 12.0
            )
            scene.pointLight = pointLight

            // ---- Root entity ----
            let root = Entity()
            root.name = "root"
            root.components[EnvironmentLightingConfigurationComponent.self] = EnvironmentLightingConfigurationComponent(
                environmentLightingWeight: 0.15
            )
            let room = Entity()
            room.name = "cinema-room-aligned-to-seat"
            scene.roomEntity = room
            scene.lastRoomLayout = nil
            root.addChild(backdropStage.root)
            backdropStage.install(RoomBackdrop(root: room), cinema: true)
            room.addChild(backdropEntity)
            room.addChild(floorEntity)
            room.addChild(rearWallEntity)
            room.addChild(leftWallEntity)
            room.addChild(rightWallEntity)
            room.addChild(ceilingEntity)
            root.addChild(screenBackplateEntity)
            root.addChild(screenEntity)
            for frameEntity in scene.screenFrameEntities {
                root.addChild(frameEntity)
            }
            room.addChild(dirLight)
            room.addChild(pointLight)
            let dockingPlacement = Entity()
            dockingPlacement.name = "cinemaDockingPlacement"
            let dock = ImmersiveVideoDock.make()
            dockingPlacement.addChild(dock)
            root.addChild(dockingPlacement)
            scene.videoDock = dock
            scene.rootEntity = root

            // Publish a fully placed docking region when the space first appears.
            updateScreenTransform()
            updateRoomPlacement()
            updateNativeVideoPresentation()
            content.add(root)
            // Never hold back the native docking region for texture I/O.
            loadAuditorium(in: room)
            do {
                let reflection = try await ImmersiveVideoDock.reflectionMaterial()
                guard !Task.isCancelled, scene.floorEntity === floorEntity else { return }
                scene.reflectiveFloor = reflection
                updateNativeVideoPresentation()
                logger.info("System video reflection material loaded")
            } catch {
                logger.error("System video reflection material failed to load: \(IndexerLogSanitizer.redactedErrorMessage(error), privacy: .private)")
            }

            // Initial transform / material updates
            updateScreenTransform()
            updateSphere()
            updateLights()

            // A transparent collision surface sits just behind the movie
            // screen so gaze+pinch anywhere around the picture toggles the
            // same floating controls used by the other immersive environments.
            let tapCatcher = Entity()
            tapCatcher.name = "cinema-tap-catcher"
            tapCatcher.components.set(InputTargetComponent(allowedInputTypes: .indirect))
            // Without this the entity is pointer-only: VoiceOver has nothing to
            // focus, so the controls panel it toggles is unreachable.
            ImmersiveTapCatcherAccessibility.apply(
                to: tapCatcher,
                isShowingControls: isShowingImmersiveControls
            )
            tapCatcher.isEnabled = appState.cinemaPresentation == .appPicture
            updateTapCatcher(tapCatcher, for: screenEntity)
            content.add(tapCatcher)
            scene.tapCatcher = tapCatcher
            scene.tapCatcherActivation = content.subscribe(to: AccessibilityEvents.Activate.self, on: tapCatcher) { _ in
                ImmersiveTapCatcherAccessibility.activate()
            }

            let controlsAnchor = Entity()
            controlsAnchor.name = "cinema-controls-anchor"
            content.add(controlsAnchor)
            scene.controlsAnchor = controlsAnchor

            if let subtitlePanel = attachments.entity(for: "immersiveSubtitle") {
                positionSubtitlePanel(subtitlePanel, for: screenEntity)
                content.add(subtitlePanel)
                scene.subtitleEntity = subtitlePanel
            }
            updateNativeVideoPresentation()

        } update: { content, attachments in
            backdropStage.attachPanel(attachments.entity(for: RoomSwitchPanel.id))
            guard scene.rootEntity != nil else { return }
            updateScreenMaterialIfNeeded()

            // Changing the cut can leave the physical edges unchanged.
            let surface = pictureSurface
            let currentScreenSize = validatedScreenSize
            if surface.needsNewMesh(after: scene.pictureSurface) { scene.screenEntity?.model?.mesh = surface.mesh() }
            if scene.pictureSurface?.pose != surface.pose { scene.lastWallPose = nil }
            scene.pictureSurface = surface
            if currentScreenSize != scene.lastScreenSize {
                if var model = scene.screenBackplateEntity?.model {
                    model.mesh = MeshResource.generateBox(
                        width: Float(currentScreenSize.width) + CinemaImmersivePlacementPolicy.screenBackplatePadding,
                        height: Float(currentScreenSize.height) + CinemaImmersivePlacementPolicy.screenBackplatePadding,
                        depth: 0.04
                    )
                    scene.screenBackplateEntity?.model = model
                }
                rebuildScreenFrame(width: Float(currentScreenSize.width), height: Float(currentScreenSize.height))
                scene.lastScreenSize = currentScreenSize
            }

            updateScreenTransform()
            updateSphere()
            updateLights()
            let projecting = backdropStage.project(engine.picturePresentation, screen: scene.screenEntity,
                state: appState, tracker: headTracker, catcher: scene.tapCatcher)
            if !projecting, let tapCatcher = scene.tapCatcher,
               let screen = scene.screenEntity {
                updateTapCatcher(tapCatcher, for: screen)
            }
            if let tapCatcher = scene.tapCatcher {
                ImmersiveTapCatcherAccessibility.apply(
                    to: tapCatcher,
                    isShowingControls: isShowingImmersiveControls
                )
            }

            // SwiftUI can replace the attachment after a preview or a new
            // source. A root entity has no parent even while already mounted.
            if projecting {
                backdropStage.projection.attach(attachments.entity(for: ImmersiveBitmapCaptions.id),
                    canvasMetres: physicalMetrics.convert(ImmersiveBitmapCaptions.canvas, to: .meters))
            } else if let picture = scene.screenEntity {
                surface.attachCaptions(attachments.entity(for: ImmersiveBitmapCaptions.id), to: picture,
                    canvasMetres: physicalMetrics.convert(ImmersiveBitmapCaptions.canvas, to: .meters))
            }
            let subtitlePanel = attachments.entity(for: "immersiveSubtitle")
            if scene.subtitleEntity !== subtitlePanel {
                if let previous = scene.subtitleEntity, content.entities.contains(where: { $0 === previous }) {
                    content.remove(previous)
                }
                scene.subtitleEntity = subtitlePanel
            }
            if let screen = scene.screenEntity, let subtitlePanel {
                if !content.entities.contains(where: { $0 === subtitlePanel }) { content.add(subtitlePanel) }
                positionSubtitlePanel(subtitlePanel, for: screen)
            }

            updateNativeVideoPresentation()
            if !isPreview {
                updateControlsAttachment(attachments.entity(for: "playerControls"), screenSize: currentScreenSize,
                                         layout: roomControlsLayout)
            }

            // Scene roots normally have no parent. Re-adding one on every
            // update also republishes its native video docking region.
            if let root = scene.rootEntity, !content.entities.contains(where: { $0 === root }) {
                content.add(root)
            }
        } attachments: {
            Attachment(id: RoomSwitchPanel.id) { RoomSwitchPanel(presentation: backdropStage.presentation) }
            Attachment(id: "playerControls") {
                if !isPreview {
                    ImmersiveControlsAttachmentContent(
                        isVisible: isShowingImmersiveControls,
                        showsScreenSizeControl: false,
                        roomControlsToggle: roomControlsToggle,
                        allowsContextualControls: !appState.isNativePlayerExpanded,
                        usesWideCinemaDeck: CinemaImmersivePlacementPolicy.needsWideDeck(
                            picture: validatedScreenSize, seat: seat),
                        space: roomPanelSpace
                    )
                    .environment(settings)
                    .onGeometryChange(for: CGSize.self, of: { $0.size }) { size in
                        roomControlsLayout = physicalMetrics.convert(size, to: .meters)
                    }
                }
            }

            Attachment(id: ImmersiveBitmapCaptions.id) {
                ImmersiveBitmapCaptions()
            }

            Attachment(id: "immersiveSubtitle") {
                if !isPreview {
                    ImmersiveScreenCaptions(baseFontSize: ScreenSizePreset.cinema.subtitleFontSize,
                        fallbackFontSize: subtitleFontSize, maxWidth: captionLayout.maxWidth, anchorsBottom: true)
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height / 2 }) { height in
                            captionRibbonHeight = height
                        }
                }
            }
        }
        .gesture(
            TapGesture()
                .targetedToAnyEntity()
                .onEnded { value in
                    guard ImmersiveControlsPolicy.shouldToggleControls(
                        hit: value.entity, catcher: scene.tapCatcher,
                        visible: isShowingImmersiveControls, revealedAt: controlsRevealedAt
                    ) else { return }
                    NotificationCenter.default.post(
                        name: .immersiveTapCatcherDidFire,
                        object: nil
                    )
                }
        )
        .preferredSurroundingsEffect(
            settings.useSurroundingsEffect && settings.environmentDarkness >= 0.5 ? .systemDark : nil
        )
        .onReceive(NotificationCenter.default.publisher(for: .immersiveTapCatcherDidFire)) { _ in
            guard !isPreview else { return }
            toggleImmersiveControls()
        }
        .onReceive(NotificationCenter.default.publisher(for: .immersiveControlCycleScreenSize)) { _ in
            // The cinema has no manual size control. Ignore external size commands.
            scheduleAutoDismiss()
        }
        .onChange(of: engine.isPlaying) { _, _ in
            // Paused: keep the panel (the guard declines and cancels the timer).
            // Playing again: count down from now.
            guard !isPreview else { return }
            scheduleAutoDismiss()
        }
        .onChange(of: accessibilityVoiceOverEnabled) { _, isRunning in
            guard !isPreview else { return }
            // The auto-dismiss guards are only consulted when a timer is
            // *scheduled*. Turning VoiceOver on mid-session left an already-armed
            // timer running, so the panel still vanished ~10s later and took the
            // space's only interface with it. Re-scheduling cancels that task;
            // the VoiceOver guard then declines to re-arm.
            //
            // Turning it back OFF needs the mirror: without re-scheduling here,
            // no timer is ever armed again and the panel stays pinned open for
            // the rest of the session.
            if isRunning {
                isShowingImmersiveControls = true
                // The panel is head-anchored, so it must track at full rate while
                // visible; `onAppear` left this idle when controls started hidden.
                headTracker.isIdle = false
            }
            scheduleAutoDismiss()
        }
        .onChange(of: isShowingImmersiveControls) { _, isShowing in
            guard !isShowing else { return }
            // The controls panel owns the drag gesture. If the panel goes away
            // mid-scrub — a tap-catcher fire toggles it off, say — its gesture
            // never delivers `onEnded`, so `.immersiveControlScrubEnded` is never
            // posted and the bracket never closes. Left stuck, the scrub guard in
            // `scheduleAutoDismiss` would block auto-dismiss for the rest of the
            // session. Closing it here makes the panel's disappearance the
            // backstop, exactly as the windowed scrubber's `onDisappear` does.
            isScrubbingImmersiveControls = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .immersiveControlScrubBegan)) { _ in
            isScrubbingImmersiveControls = true
            // Setting the flag alone was inert: the guard is only consulted when
            // a timer is *scheduled*, so a timer already armed before the drag
            // began kept running and still hid the panel mid-pinch. Re-scheduling
            // cancels that in-flight task, and the scrub guard then declines to
            // re-arm it until the bracket closes.
            scheduleAutoDismiss()
        }
        .onReceive(NotificationCenter.default.publisher(for: .immersiveControlScrubEnded)) { _ in
            isScrubbingImmersiveControls = false
            scheduleAutoDismiss()
        }
        .onImmersiveControlActivity {
            scheduleAutoDismiss()
        }
        .onChange(of: controlPreferencesData) { _, _ in
            scheduleAutoDismiss()
        }
        .task {
            roomAudioSceneID = await appState.spatialAudioManager.attachConnectedRoomScene()
        }
        .modifier(RoomSwitchHost(stage: backdropStage, tracker: headTracker, screen: { scene.screenEntity }))
        .onAppear {
            logger.info("Cinema immersive space appeared")
            immersiveAppearance = appState.immersiveSpaceDidAppear(.cinemaEnvironment)
            if !isPreview { enterMovie() }
            // Controls start hidden, so begin in the idle (slow, ~500 ms) poll
            // cadence rather than publishing head transforms at 60 Hz. The tap
            // handler flips this to false while controls are visible.
            headTracker.isIdle = !isShowingImmersiveControls
            headTracker.start()
            logger.debug("Head tracking started")
        }
        .onChange(of: isPreview) { _, preview in
            // A movie can be opened without closing an existing room.
            settings.previewLightsDimmed = false
            if preview {
                appState.spatialAudioManager.exitImmersiveMode()
                isShowingImmersiveControls = false
            } else {
                enterMovie()
            }
            headTracker.isIdle = !isShowingImmersiveControls
        }
        .task(id: isPreview) {
            guard !isPreview else { return }
            await loadSubtitleAppearance()
        }
        .onDisappear {
            logger.info("Cinema immersive space disappeared")
            if let ticket = scene.preshowTicket {
                settings.preshow.roomUnavailable(ticket)
                scene.preshowTicket = nil
            }
            if let roomAudioSceneID { appState.spatialAudioManager.releaseRoomScene(roomAudioSceneID) }
            roomAudioSceneID = nil
            let retired = appState.retireImmersiveSpace(appearance: immersiveAppearance)
            immersiveAppearance = nil
            if retired, !isPreview { appState.spatialAudioManager.exitImmersiveMode() }
            settings.previewLightsDimmed = false
            headTracker.stop()
            logger.debug("Head tracking stopped")
            scene.didAnchorScreenToHead = false
            scene.resetInteractionState()
            roomControlsLayout = .zero
            captionRibbonHeight = 0
            isShowingImmersiveControls = false
        }
    }

    // MARK: - Update helpers

    private func enterMovie() {
        appState.spatialAudioManager.enterImmersiveMode()
        isShowingImmersiveControls = ImmersiveControlsPolicy.initialControlsVisibility(
            isVoiceOverRunning: accessibilityVoiceOverEnabled
        )
    }

    private var roomControlsToggle: (() -> Void)? {
        guard appState.cinemaPresentation.needsRoomLauncher else { return nil }
        return { toggleImmersiveControls() }
    }

    private func updateControlsAttachment(_ panel: ViewAttachmentEntity?, screenSize: CGSize, layout: CGSize) {
        guard let anchor = scene.controlsAnchor else { return }
        ImmersiveControlsAttachment.synchronize(panel, under: anchor)
        // Both playback paths share the same wall. A head-relative panel
        // could overlap the movie or end up behind the next row.
        if backdropStage.projection.active {
            let pose = RoomControlsPlacement.pose(eye: backdropStage.projection.root.position(relativeTo: nil),
                                                   headForward: backdropStage.projection.forward)
            if let panel { RoomControlsPlacement.hang(panel, height: Float(layout.height)) }
            roomPanelSpace.offer(RoomControlsPlacement.panelHeight(elevation: pose.elevation))
            anchor.position = pose.position
            anchor.orientation = pose.orientation
            anchor.scale = SIMD3(repeating: pose.scale)
        } else if let screen = scene.screenEntity, let panel {
            let entry = CinemaImmersivePlacementPolicy.eyePosition(placementHeadTransform)
            let eye = scene.eyeForControls(isShowing: isShowingImmersiveControls, seat: seat, present: {
                guard headTracker.isTracking else { return nil }
                return CinemaImmersivePlacementPolicy.eyePosition(headTracker.headTransform)
            }, entry: entry)
            let forward = screen.orientation.act([0, 0, -1])
            let point = Float(physicalMetrics.convert(CGFloat(1), to: .meters))
            let drop = CinemaImmersivePlacementPolicy.panelMaximumDrop(for: seat)
            let deckPoints = ImmersiveControlsAttachmentContent.width(
                wide: CinemaImmersivePlacementPolicy.needsWideDeck(picture: validatedScreenSize, seat: seat))
            if let height = CinemaImmersivePlacementPolicy.roomPanelHeight(
                eye: eye, screen: screen.position, orientation: screen.orientation, screenSize: screenSize,
                width: Float(deckPoints) * point, metresPerPoint: point, maximumDrop: drop), point > 0 {
                roomPanelSpace.offer(CGFloat(height / point))
            }
            if let deck = CinemaImmersivePlacementPolicy.nativeRoomControlsPlacement(
                eye: eye, screen: screen.position, orientation: screen.orientation, screenSize: screenSize,
                bounds: CinemaImmersivePlacementPolicy.nativeRoomControlsBounds(panel.attachment.bounds, layout: layout),
                metresPerPoint: point, maximumDrop: drop
            ) {
                if let picker = engine.immersiveRoomPickerID, CinemaImmersivePlacementPolicy.roomPickerNeedsTwoColumns(deck) {
                    engine.narrowImmersiveRoomPicker(picker)
                }
                let placement = CinemaImmersivePlacementPolicy.unobstructedControls(
                    deck, seat: seat, eye: eye, forward: forward, leaned: simd_dot(eye - entry, forward)
                )
                panel.position = .zero
                anchor.position = placement.position
                anchor.orientation = screen.orientation
                anchor.scale = SIMD3(repeating: placement.scale)
            }
        }
        #if DEBUG && targetEnvironment(simulator)
        if isShowingImmersiveControls, !scene.reportedControlsAttachment,
           let panel, FunctionalSimulatorQA.isEnabled, QARuntimeOptions.playerAutoOpenMenu == "immersiveTimeline" {
            scene.reportedControlsAttachment = true
            let world = panel.position(relativeTo: nil)
            logger.info("QA Cinema controls attachment: parent=\(panel.parent === anchor) enabled=\(panel.isEnabledInHierarchy) x=\(world.x) y=\(world.y) z=\(world.z)")
        }
        #endif
    }

    private func toggleImmersiveControls() {
        if !isShowingImmersiveControls { controlsRevealedAt = ProcessInfo.processInfo.systemUptime }
        isShowingImmersiveControls.toggle()
        headTracker.isIdle = !isShowingImmersiveControls
        scheduleAutoDismiss()
    }

    private func updateScreenTransform() {
        scene.updateScreenTransform(headTransform: placementHeadTransform, settings: settings,
                                    screenSize: validatedScreenSize, stage: backdropStage)
    }

    private func updateNativeVideoPresentation() {
        scene.updateNativeVideoPresentation(appState.cinemaPresentation, screenSize: validatedScreenSize,
                                            reflections: settings.movieReflections && !dimFlashingLights,
                                            projectionActive: backdropStage.projection.active)
    }

    private var houseLights: AsterLighting {
        if isPreview { return settings.previewLighting(reduceMotion: accessibilityReduceMotion) }
        return settings.movieLighting(requested: engine.isPlaybackRequested, ended: engine.hasPlaybackEnded,
                                      failed: engine.playbackState == .failed, reduceMotion: accessibilityReduceMotion,
                                      paused: engine.pausedInCinema)
    }

    private func updateSphere() {
        let lights = houseLights
        let effectiveDarkness = settings.backdropDarkness(for: lights)

        let shouldShow = CinemaImmersivePlacementPolicy.shouldShowBackdrop(
            immersionStyleRaw: settings.immersionStyleRaw,
            environmentDarkness: effectiveDarkness
        )

        if let backdrop = scene.backdropEntity {
            // Gate visibility with isEnabled (add/remove-style) and drive the
            // darkness through the material's own alpha. visionOS 27 renders an
            // OpacityComponent-carrying opaque closed sphere as transparent,
            // which washed out and doubled the enclosing backdrop, so the entity
            // OpacityComponent fade was removed here.
            //
            // Rebuild the (allocating) backdrop material ONLY when visibility or
            // effective darkness actually changed — the previous unconditional
            // per-frame replacement recreated an UnlitMaterial 60×/s while the
            // backdrop was visible. Toggling isEnabled every frame is cheap.
            let visibilityChanged = shouldShow != scene.lastBackdropVisible
            let darknessChanged = effectiveDarkness != scene.lastEnvironmentDarkness
            backdrop.isEnabled = shouldShow
            if shouldShow && (visibilityChanged || darknessChanged) {
                let opacity = CinemaImmersivePlacementPolicy.backdropOpacity(for: effectiveDarkness)
                backdrop.model?.materials = [Self.makeBackdropMaterial(opacity: opacity)]
            }
            scene.lastBackdropVisible = shouldShow
        }
        scene.auditorium?.illuminate(lights)
        scene.lastEnvironmentDarkness = effectiveDarkness

        updateRoomPlacement()
    }

    private func loadAuditorium(in room: Entity) {
        let ticket = isPreview ? nil : settings.preshow.ticket(for: appState.activeAVPlayer.map(ObjectIdentifier.init))
        scene.preshowTicket = ticket
        scene.auditoriumTask = Task { @MainActor in
            defer { if scene.roomEntity === room { scene.auditoriumTask = nil } }
            do {
                let asked = ContinuousClock.now
                let hall = try await AsterCinema.load()
                PlaybackTrace.emit("Cinema hall loaded in \(Int((asked.duration(to: .now) / .milliseconds(1)).rounded())) ms")
                guard !Task.isCancelled, scene.roomEntity === room else { return }
                hall.place(seat)
                hall.illuminate(houseLights)
                room.addChild(hall.root)
                scene.auditorium = hall
                if let ticket {
                    settings.preshow.didLoad(ticket) { [weak hall] in hall?.houseLightsSettled == true }
                }
                // Replace the shell and its floor together. Transfer the
                // reflection immediately, without waiting for diffuse light.
                scene.hideLoadingShell()
                updateNativeVideoPresentation()
                // Never delay room entry or the preshow for the optional shader.
                do {
                    let diffuse = try await ShaderGraphMaterial(named: "/AsterBounce/Material",
                                                               from: "AsterBounce", in: realityKitContentBundle)
                    guard !Task.isCancelled, scene.roomEntity === room, scene.auditorium === hall else { return }
                    hall.installDiffuse(diffuse)
                    updateNativeVideoPresentation()
                } catch {
                    if !Task.isCancelled { logger.error("Cinema diffuse light unavailable; keeping baked lighting") }
                }
            } catch {
                guard !Task.isCancelled, scene.roomEntity === room else { return }
                if let ticket { settings.preshow.roomUnavailable(ticket) }
                logger.error("Cinema asset unavailable; keeping blackout shell: \(IndexerLogSanitizer.redactedErrorMessage(error), privacy: .private)")
            }
        }
    }

    private func updateRoomPlacement() {
        scene.updateRoomPlacement(headTransform: placementHeadTransform, screenSize: validatedScreenSize, seat: seat)
    }

    private func updateLights() {
        guard let dirLight = scene.directionalLight,
              let pointLight = scene.pointLight else { return }

        let intensity = Float(settings.ambientLighting)

        if settings.ambientLighting != scene.lastAmbientLighting {
            dirLight.components[DirectionalLightComponent.self] = DirectionalLightComponent(
                color: .white,
                intensity: intensity
            )
            pointLight.components[PointLightComponent.self] = PointLightComponent(
                color: .white,
                intensity: intensity,
                attenuationRadius: 10.0
            )
            scene.lastAmbientLighting = settings.ambientLighting
        }

        pointLight.position = [0, 2, 0]
    }

    private func updateTapCatcher(_ tapCatcher: Entity, for screen: Entity) {
        let screenSize = validatedScreenSize
        // Regenerate the collision shape + component only when the screen size
        // changes; otherwise reuse the cached shape and just reposition. Building
        // a fresh ShapeResource + CollisionComponent every frame was pure churn.
        if screenSize != scene.lastTapCatcherSize || scene.tapCatcherShape == nil {
            let shape = ShapeResource.generateBox(
                size: ImmersiveControlsPolicy.tapCatcherSize(
                    screenWidth: Float(screenSize.width),
                    screenHeight: Float(screenSize.height)
                )
            )
            scene.tapCatcherShape = shape
            scene.lastTapCatcherSize = screenSize
            tapCatcher.components.set(
                CollisionComponent(shapes: [shape], mode: .trigger, filter: .default)
            )
        }
        let screenPosition = screen.position(relativeTo: nil)
        let screenOrientation = screen.orientation(relativeTo: nil)
        tapCatcher.position = ImmersiveControlsPolicy.tapCatcherPosition(
            forScreenPosition: screenPosition,
            screenOrientation: screenOrientation
        )
        tapCatcher.orientation = screenOrientation
    }

    private func positionSubtitlePanel(_ panel: Entity, for screen: Entity) {
        let unit = physicalMetrics.convert(CGSize(width: 1, height: 1), to: .meters)
        if backdropStage.projection.active {
            backdropStage.projection.placeRibbon(panel, designWidth: captionLayout.maxWidth, metresPerPoint: unit.width)
            return
        }
        scene.pictureSurface?.placeRibbon(panel, on: screen, preferredScale: captionLayout.scale(
            metresPerPoint: unit.height, ribbonHeight: captionRibbonHeight))
    }

    @MainActor
    private func loadSubtitleAppearance() async {
        let storedSize = try? await appState.settingsManager.playerSubtitleFontSize()
        guard !Task.isCancelled else { return }
        subtitleFontSize = SubtitleSettingsPolicy.resolvedSavedFontSize(storedSize)
    }

    private func scheduleAutoDismiss() {
        scene.autoDismissTask?.cancel()
        guard isShowingImmersiveControls else { return }
        guard let delay = controlPreferences.autoHideDelay else { return }
        // Under VoiceOver the panel is the only reachable interface in the space;
        // letting it time out would strand the user in an empty environment.
        guard ImmersiveControlsPolicy.shouldAutoDismissControls(
            isVoiceOverRunning: accessibilityVoiceOverEnabled,
            isChoosingTrack: engine.hasOpenImmersiveControlPanel,
            isPaused: !engine.isPlaying
        ) else { return }
        scene.autoDismissTask = Task {
            try? await Task.sleep(
                for: ImmersiveControlsPolicy.autoDismissDelay(
                    isScrubbing: isScrubbingImmersiveControls,
                    normalDelay: delay
                )
            )
            guard !Task.isCancelled, !engine.hasOpenImmersiveControlPanel else { return }
            performOptionalAnimation(.easeInOut(duration: 0.25)) {
                isShowingImmersiveControls = false
            }
            headTracker.isIdle = true
        }
    }

    private func performOptionalAnimation(_ animation: Animation, updates: () -> Void) {
        if accessibilityReduceMotion {
            updates()
        } else {
            withAnimation(animation, updates)
        }
    }

    private func currentMaterialSourceID() -> ObjectIdentifier? {
        guard appState.cinemaPresentation == .appPicture else { return nil }
        if let renderer = appState.activeVideoRenderer {
            return ObjectIdentifier(renderer)
        }
        return appState.activeAVPlayer.map(ObjectIdentifier.init)
    }

    private func makeScreenMaterial() -> RealityKit.Material {
        // A hidden VideoMaterial still owns a video target. Release it when AVKit
        // takes over, rather than leaving two renderers attached to the same player.
        guard appState.cinemaPresentation == .appPicture else { return makeFallbackScreenMaterial() }
        if let renderer = appState.activeVideoRenderer {
            if let material = attemptVideoMaterial({ VideoMaterial(videoRenderer: renderer) }) {
                logger.debug("Created VideoMaterial from videoRenderer")
                return material
            }
            logger.warning("VideoMaterial(videoRenderer:) failed; using fallback")
        }
        if let player = appState.activeAVPlayer {
            if let material = attemptVideoMaterial({ VideoMaterial(avPlayer: player) }) {
                logger.debug("Created VideoMaterial from avPlayer")
                return material
            }
            logger.warning("VideoMaterial(avPlayer:) failed; using fallback")
        }
        logger.debug("No active video source; using fallback screen material")
        return makeFallbackScreenMaterial()
    }

    private func makeFallbackScreenMaterial() -> RealityKit.Material {
        var material = UnlitMaterial()
        material.color = .init(tint: .black)
        return material
    }

    private func attemptVideoMaterial(_ factory: () throws -> VideoMaterial) -> VideoMaterial? {
        do {
            return try factory()
        } catch {
            let reason = IndexerLogSanitizer.redactedErrorMessage(error)
            logger.error("VideoMaterial creation failed: \(reason, privacy: .private)")
            return nil
        }
    }

    private static func makeShellMaterial(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) -> RealityKit.Material {
        var material = UnlitMaterial()
        material.color.tint = UIColor(red: red, green: green, blue: blue, alpha: alpha)
        return material
    }

    /// Builds the enclosing backdrop material with darkness baked into the tint
    /// alpha. Used instead of an entity `OpacityComponent` so the opaque closed
    /// sphere keeps rendering correctly on visionOS 27 (Finding 4).
    private static func makeBackdropMaterial(opacity: Float) -> UnlitMaterial {
        var material = UnlitMaterial()
        material.color.tint = UIColor(red: 0.045, green: 0.050, blue: 0.080, alpha: CGFloat(opacity))
        return material
    }

    private static func makeScreenFrameEntities(width: Float, height: Float) -> [ModelEntity] {
        let horizontalMesh = MeshResource.generateBox(
            width: width + CinemaImmersivePlacementPolicy.frameThickness * 2,
            height: CinemaImmersivePlacementPolicy.frameThickness,
            depth: CinemaImmersivePlacementPolicy.frameDepth
        )
        let verticalMesh = MeshResource.generateBox(
            width: CinemaImmersivePlacementPolicy.frameThickness,
            height: height + CinemaImmersivePlacementPolicy.frameThickness * 2,
            depth: CinemaImmersivePlacementPolicy.frameDepth
        )
        let material = makeShellMaterial(red: 0.006, green: 0.007, blue: 0.009, alpha: 1.0)
        let top = ModelEntity(mesh: horizontalMesh, materials: [material])
        top.name = "cinemaScreenFrameTop"
        let bottom = ModelEntity(mesh: horizontalMesh, materials: [material])
        bottom.name = "cinemaScreenFrameBottom"
        let left = ModelEntity(mesh: verticalMesh, materials: [material])
        left.name = "cinemaScreenFrameLeft"
        let right = ModelEntity(mesh: verticalMesh, materials: [material])
        right.name = "cinemaScreenFrameRight"
        return [top, bottom, left, right]
    }

    private func rebuildScreenFrame(width: Float, height: Float) {
        let parent = scene.rootEntity
        scene.screenFrameEntities.forEach { $0.removeFromParent() }
        scene.screenFrameEntities = Self.makeScreenFrameEntities(width: width, height: height)
        scene.screenFrameEntities.forEach { parent?.addChild($0) }
    }

    private var placementHeadTransform: simd_float4x4? {
        scene.placement(for: headTracker)
    }

    private func updateScreenMaterialIfNeeded() {
        let sourceID = currentMaterialSourceID()
        guard sourceID != scene.lastMaterialSourceID else { return }
        scene.screenEntity?.model?.materials = [makeScreenMaterial()]
        scene.lastMaterialSourceID = sourceID
        logger.debug("Screen material updated")
    }
}
// MARK: - Room scene updates (moved from CinemaImmersiveContent; testable without a scene)

extension CinemaSceneEntities {
    /// Was CinemaImmersiveContent.updateScreenTransform(); the view passes what it read.
    @MainActor func updateScreenTransform(headTransform: simd_float4x4?, settings: CinemaSettings,
                                          screenSize: CGSize, stage backdropStage: RoomSwitchStage) {
        let scene = self
        guard let screen = scene.screenEntity else { return }
        let placement = CinemaImmersivePlacementPolicy.screenPosition(
            settings: settings,
            headTransform: headTransform
        )

        if let last = scene.lastWallPose, last.position == placement.position,
           last.target == placement.lookAt, last.size == scene.lastScreenSize { return }
        scene.lastWallPose = (placement.position, placement.lookAt, scene.lastScreenSize)
        let wasAnchored = scene.didAnchorScreenToHead
        let isAnchored = headTransform != nil
        if wasAnchored != isAnchored {
            if isAnchored {
                logger.info("Screen anchored to head tracking")
            } else {
                logger.info("Screen placement reverted to fallback (head tracking lost or unavailable)")
            }
        }

        screen.look(at: placement.lookAt, from: placement.position, relativeTo: nil, forward: .positiveZ)
        let authored = screen.orientation
        backdropStage.authoredFace = .init(center: placement.position, orientation: authored,
            size: [Float(AsterSeat.maximumWidth), Float(AsterSeat.maximumHeight)])
        let center = placement.position + authored.act(scene.pictureSurface?.pose.offset ?? .zero)
        if let surface = scene.pictureSurface { screen.orientation = surface.orientation(from: authored) }
        let forward = normalizeOrFallback(
            vector3(screen.transform.matrix.columns.2),
            fallback: SIMD3<Float>(0, 0, 1)
        )
        scene.screenBackplateEntity?.orientation = screen.orientation
        scene.screenBackplateEntity?.position = center - forward * 0.035
        screen.position = center + forward * CinemaImmersivePlacementPolicy.screenForwardOffset
        for frameEntity in scene.screenFrameEntities {
            frameEntity.orientation = screen.orientation
        }
        positionScreenFrameEntities(
            screenSize: screenSize,
            center: center,
            forward: forward,
            right: normalizeOrFallback(vector3(screen.transform.matrix.columns.0), fallback: SIMD3<Float>(1, 0, 0)),
            up: normalizeOrFallback(vector3(screen.transform.matrix.columns.1), fallback: SIMD3<Float>(0, 1, 0))
        )
        scene.didAnchorScreenToHead = isAnchored
    }

    /// Was CinemaImmersiveContent.updateNativeVideoPresentation().
    @MainActor func updateNativeVideoPresentation(_ presentation: CinemaPresentation, screenSize: CGSize,
                                                  reflections: Bool, projectionActive: Bool) {
        let scene = self
        scene.applyPresentation(presentation, screenSize: screenSize,
                                reflections: reflections)
        if projectionActive {
            scene.screenEntity?.isEnabled = false
            scene.screenBackplateEntity?.isEnabled = false
            for frame in scene.screenFrameEntities { frame.isEnabled = false }
        }
    }

    /// Was CinemaImmersiveContent.updateRoomPlacement().
    @MainActor func updateRoomPlacement(headTransform placementHeadTransform: simd_float4x4?, screenSize validatedScreenSize: CGSize,
                                        seat: AsterSeat) {
        let scene = self
        guard let room = scene.roomEntity, let screen = scene.screenEntity else { return }
        let layout = CinemaImmersivePlacementPolicy.roomLayout(
            headTransform: placementHeadTransform, screenPosition: screen.position(relativeTo: nil),
            screenOrientation: screen.orientation(relativeTo: nil), screenSize: validatedScreenSize,
            seatOffset: .zero
        )
        guard layout != scene.lastRoomLayout else { return }
        scene.lastRoomLayout = layout

        // Only the shell follows this anchor. The video, AVKit dock and
        // attachments keep their existing world-space placement and ownership.
        room.position = layout.eye
        room.orientation = layout.orientation
        let center = layout.center
        let size = layout.size
        let floorScale = SIMD3<Float>(size.x / CinemaImmersivePlacementPolicy.floorWidth, 1,
                                      size.z / CinemaImmersivePlacementPolicy.floorDepth)
        scene.auditorium?.place(seat)
        scene.floorEntity?.position = [center.x, AsterSeat.floorY - seat.eye.y, center.z]
        scene.floorEntity?.scale = floorScale
        scene.ceilingEntity?.position = [center.x, layout.upper.y, center.z]
        scene.ceilingEntity?.scale = floorScale
        scene.rearWallEntity?.position = [center.x, center.y, layout.lower.z]
        scene.rearWallEntity?.scale = [size.x / CinemaImmersivePlacementPolicy.wallWidth,
                                      size.y / CinemaImmersivePlacementPolicy.wallHeight, 1]
        let sideScale = SIMD3<Float>(1, size.y / CinemaImmersivePlacementPolicy.wallHeight,
                                     size.z / CinemaImmersivePlacementPolicy.sideWallDepth)
        scene.leftWallEntity?.position = [layout.lower.x, center.y, center.z]
        scene.leftWallEntity?.scale = sideScale
        scene.rightWallEntity?.position = [layout.upper.x, center.y, center.z]
        scene.rightWallEntity?.scale = sideScale
        scene.backdropEntity?.position = layout.seat
        let radius = simd_length(simd_max(simd_abs(layout.lower - layout.seat), simd_abs(layout.upper - layout.seat)))
        let backdropScale = max(1, (radius + 0.1) / CinemaImmersivePlacementPolicy.backdropRadius)
        scene.backdropEntity?.scale = [-backdropScale, backdropScale, backdropScale]
    }

    @MainActor private func positionScreenFrameEntities(
        screenSize validatedScreenSize: CGSize,
        center: SIMD3<Float>,
        forward: SIMD3<Float>,
        right: SIMD3<Float>,
        up: SIMD3<Float>
    ) {
        let scene = self
        guard scene.screenFrameEntities.count == 4 else { return }
        let width = Float(validatedScreenSize.width)
        let height = Float(validatedScreenSize.height)
        let frameOffset = CinemaImmersivePlacementPolicy.frameThickness / 2
        // Keep the near edge of the trim behind the video, even when
        // looking up from the front row.
        let front = center - forward * (CinemaImmersivePlacementPolicy.frameDepth / 2)
        scene.screenFrameEntities[0].position = front + up * (height / 2 + frameOffset)
        scene.screenFrameEntities[1].position = front - up * (height / 2 + frameOffset)
        scene.screenFrameEntities[2].position = front - right * (width / 2 + frameOffset)
        scene.screenFrameEntities[3].position = front + right * (width / 2 + frameOffset)
    }

    private func normalizeOrFallback(_ value: SIMD3<Float>, fallback: SIMD3<Float>) -> SIMD3<Float> {
        let lengthSquared = simd_length_squared(value)
        guard lengthSquared > .leastNonzeroMagnitude else { return fallback }
        return value / sqrt(lengthSquared)
    }

    private func vector3(_ column: SIMD4<Float>) -> SIMD3<Float> {
        SIMD3<Float>(column.x, column.y, column.z)
    }
}

#endif
