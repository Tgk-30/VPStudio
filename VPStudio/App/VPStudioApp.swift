import SwiftUI
#if os(visionOS)
import RealityKit
import UIKit
#endif
#if os(macOS)
import AppKit
#endif

// MARK: - macOS App Delegate

#if os(macOS)
/// Prevents macOS from terminating the app when the player window closes
/// while the main window is suppressed (zero-window transient state).
final class VPStudioAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
        false
    }
}
#endif

// MARK: - App

@main
struct VPStudioApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(VPStudioAppDelegate.self) private var appDelegate
    #endif

    init() {
        // Large shared image/data cache so posters & backdrops load from disk (~1ms) instead of
        // re-fetching over the network on every tab switch / scroll-back. Cached bytes are identical
        // to the network response — same resolution, zero quality change.
        URLCache.shared = URLCache(memoryCapacity: 50_000_000, diskCapacity: 300_000_000)
        #if DEBUG
        MainThreadPacingProbe.startIfRequested()
        #endif
        // QA only: nothing starts unless a launch variable asks for it.
        QAResponsivenessTrace.startIfRequested()
        QAResponsivenessTrace.launchStep("app-init")
    }

    @State private var appState = AppState()
    @State private var sharedEngine = VPPlayerEngine()
    #if os(visionOS)
    @State private var cinemaSettings = CinemaSettings()
    @State private var hdriImmersionStyle: ImmersionStyle = .full
    @State private var customEnvImmersionStyle: ImmersionStyle = .full
    @State private var cinemaImmersionStyle: ImmersionStyle = .full
    #endif

    var body: some SwiftUI.Scene {
        WindowGroup(id: "main") {
            mainWindowContent
                .environment(appState)
                #if DEBUG
                .background(RestoredPlayerRecoveryQALauncher())
                #endif
                #if os(visionOS)
                .environment(cinemaSettings)
                .onReceive(NotificationCenter.default.publisher(for: .appDidResetAllData)) { _ in
                    cinemaSettings.resetToDefaults()
                }
                .modifier(RoomResetDismissal(appState: appState))
                #endif
        }
        .defaultSize(width: 1280, height: 780)
        #if os(macOS)
        .windowResizability(.contentMinSize)
        #endif
        #if os(visionOS)
        // No system window plate: the browser draws its own glass
        // (`MainWindowGlassSurface`) and the player its own backdrop. With the
        // system's plate, hiding the player for a room left a blank dark
        // window floating in front of the room's screen on the headset.
        .windowStyle(.plain)
        // The browser hosts the player in this window. While a room shows the
        // movie, its window bar and close control go too (see the player group).
        .persistentSystemOverlays(appState.hidesPlayerWindowForRoom ? .hidden : .automatic)
        #endif

        WindowGroup(id: "player", for: PlayerSessionRequest.self) { $request in
            Group {
                if let request {
                    PlayerSessionWindowContent(request: request, activeSession: appState.activePlayerSession,
                                               contentRevision: appState.playerSessionContentRevision)
                        .id(request.id)
                        .environment(sharedEngine)
                        #if os(visionOS)
                        .environment(cinemaSettings)
                        #endif
                } else {
                    RestoredPlayerUnavailableView(request: nil)
                }
            }
            .modifier(PlayerLanguageHost())
            .environment(appState)
            .modifier(VPCinematicAppearanceModifier())
        }
        .restorationBehavior(.disabled)
        .defaultSize(width: 1400, height: 788)
        #if os(macOS) || os(visionOS)
        .windowStyle(.plain)
        #endif
        #if os(visionOS)
        .windowResizability(.automatic)
        // The window bar and close control go while a room shows the movie,
        // and come back when the window does.
        .persistentSystemOverlays(appState.hidesPlayerWindowForRoom ? .hidden : .automatic)
        #endif

        #if os(visionOS)
        ImmersiveSpace(id: "hdriSkybox") {
            HDRISkyboxEnvironment()
                .environment(appState)
                .environment(sharedEngine)
                .environment(cinemaSettings)
                .onChange(of: appState.isNativePlayerExpanded, initial: true) { _, expanded in
                    guard NativeImmersionStylePolicy.shouldApplyExpansionChange(
                        isExpanded: expanded, isAppSpaceOpen: appState.isImmersiveSpaceOpen
                    ) else { return }
                    hdriImmersionStyle = expanded ? .progressive : .full
                }
                .onDisappear { hdriImmersionStyle = .full }
        }
        .immersionStyle(selection: nativeCompatibleImmersionStyle($hdriImmersionStyle), in: .progressive, .full)
        .upperLimbVisibility(.visible)

        ImmersiveSpace(id: "customEnvironment") {
            CustomEnvironmentView()
                .environment(appState)
                .environment(sharedEngine)
                .environment(cinemaSettings)
                .onChange(of: appState.isNativePlayerExpanded, initial: true) { _, expanded in
                    guard NativeImmersionStylePolicy.shouldApplyExpansionChange(
                        isExpanded: expanded, isAppSpaceOpen: appState.isImmersiveSpaceOpen
                    ) else { return }
                    customEnvImmersionStyle = expanded ? .progressive : .full
                }
                .onDisappear { customEnvImmersionStyle = .full }
        }
        .immersionStyle(selection: nativeCompatibleImmersionStyle($customEnvImmersionStyle), in: .progressive, .full)
        .upperLimbVisibility(.visible)

        ImmersiveSpace(id: "cinemaEnvironment") {
            CinemaImmersiveContent(settings: cinemaSettings)
                .environment(appState)
                .environment(sharedEngine)
                .onAppear {
                    // The SwiftUI ImmersionStyle binding is the runtime source of
                    // truth for the enclosing scene. Seed it from the persisted
                    // CinemaSettings selection when the space opens.
                    cinemaImmersionStyle = appState.isNativePlayerExpanded ? .progressive : Self.immersionStyle(for: cinemaSettings.immersionStyle)
                }
                .onChange(of: appState.isNativePlayerExpanded) { _, expanded in
                    guard NativeImmersionStylePolicy.shouldApplyExpansionChange(
                        isExpanded: expanded, isAppSpaceOpen: appState.isImmersiveSpaceOpen
                    ) else { return }
                    cinemaImmersionStyle = expanded ? .progressive : Self.immersionStyle(for: cinemaSettings.immersionStyle)
                }
                .onDisappear { cinemaImmersionStyle = Self.immersionStyle(for: cinemaSettings.immersionStyle) }
                .onChange(of: cinemaSettings.immersionStyleRaw) { _, newRaw in
                    // The cinema settings panel is the only UI that switches
                    // style. `ImmersionStyle` is opaque and can't be read back,
                    // so mirror every persisted change into the live binding —
                    // otherwise Mixed / Progressive silently behave like Full.
                    let style = CinemaImmersionStyle(rawValue: newRaw) ?? .full
                    cinemaImmersionStyle = appState.isNativePlayerExpanded ? .progressive : Self.immersionStyle(for: style)
                }
        }
        .immersionStyle(selection: nativeCompatibleImmersionStyle($cinemaImmersionStyle), in: .mixed, .progressive, .full)
        .upperLimbVisibility(.visible)
        #endif
    }

    @ViewBuilder private var mainWindowContent: some View {
        #if os(visionOS)
        #if DEBUG && targetEnvironment(simulator)
        if QARuntimeOptions.dedicatedPlayerWindow {
            ContentView()
        } else {
            BrowserPlaybackWindow(engine: sharedEngine, cinemaSettings: cinemaSettings)
        }
        #else
        BrowserPlaybackWindow(engine: sharedEngine, cinemaSettings: cinemaSettings)
        #endif
        #else
        ContentView()
        #endif
    }

    #if os(visionOS)
    private func nativeCompatibleImmersionStyle(_ selection: Binding<ImmersionStyle>) -> Binding<ImmersionStyle> {
        // AVKit needs a window-compatible space from its first frame. Waiting
        // for the space's onAppear opens Full first and then changes its style.
        return Binding(
            get: { appState.isNativePlayerExpanded ? .progressive : selection.wrappedValue },
            set: { selection.wrappedValue = $0 }
        )
    }

    /// Maps the serializable ``CinemaImmersionStyle`` proxy onto the concrete
    /// SwiftUI `ImmersionStyle` the scene binding drives. Full encloses the
    /// viewer; Mixed keeps the physical room; Progressive is the portal style.
    private static func immersionStyle(for style: CinemaImmersionStyle) -> any ImmersionStyle {
        switch style {
        case .mixed: return .mixed
        case .progressive: return .progressive
        case .full: return .full
        }
    }
    #endif
}

#if os(visionOS)
extension EnvironmentValues {
    @Entry var resizablePlaybackHost: ObjectIdentifier? = nil
}

/// SwiftUI's disabled hit testing stops at the hosting view. The transparent
/// UIWindow can still return that view for every point in front of the movie.
/// Follow only the presenting window, not AVKit's or the room's windows.
struct RoomWindowInteraction: UIViewRepresentable {
    let suppressed: Bool

    final class Probe: UIView {
        // One active player. A replacement can attach before the old view
        // dismantles, and must not save the old probe's disabled state.
        private static weak var owner: Probe?
        private weak var coveredWindow: UIWindow?
        private var wasInteractive = true
        private var wasAccessibilityHidden = false
        var suppressed = false {
            didSet { reconcile() }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            reconcile()
        }

        private func reconcile() {
            let host = suppressed && window?.windowScene?.session.role == .windowApplication ? window : nil
            guard coveredWindow !== host else { return }
            coveredWindow?.isUserInteractionEnabled = wasInteractive
            coveredWindow?.accessibilityElementsHidden = wasAccessibilityHidden
            coveredWindow = host
            guard let host else { return }
            if let previous = Self.owner, previous !== self, previous.coveredWindow === host {
                previous.suppressed = false
            }
            Self.owner = self
            wasInteractive = host.isUserInteractionEnabled
            wasAccessibilityHidden = host.accessibilityElementsHidden
            host.isUserInteractionEnabled = false
            host.accessibilityElementsHidden = true
        }
    }

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) { probe.suppressed = suppressed }
    static func dismantleUIView(_ probe: Probe, coordinator: ()) { probe.suppressed = false }
}

private struct BrowserPlaybackWindow: View {
    @Environment(AppState.self) private var appState
    @State private var playback = BrowserHostedPlaybackSlot()
    @State private var browserScene: UIWindowScene?
    @State private var returnGeometry: (scene: ObjectIdentifier, size: CGSize)?
    let engine: VPPlayerEngine
    let cinemaSettings: CinemaSettings

    var body: some View {
        let showsPlayer = playback.request != nil
        ZStack {
            ContentView(isCoveredByHostedPlayer: showsPlayer)
                // Keep the hidden grid at its old width instead of relaying
                // out every poster whenever the movie changes shape.
                .frame(width: returnGeometry?.size.width, height: returnGeometry?.size.height)
                .frame(width: showsPlayer ? 0 : nil, height: showsPlayer ? 0 : nil)
                .opacity(showsPlayer ? 0 : 1)
                .allowsHitTesting(!showsPlayer)
                .accessibilityHidden(showsPlayer)
                .environment(\.artworkDemandSuspended, showsPlayer)
                .environment(\.browserCoveredByHostedPlayback, showsPlayer)
                .environment(\.startBrowserHostedPlayback, start)
            if let request = playback.request {
                PlayerSessionWindowContent(
                    request: request, activeSession: appState.activePlayerSession,
                    contentRevision: appState.playerSessionContentRevision
                )
                .id(request.id)
                .environment(engine)
                .environment(cinemaSettings)
                .environment(\.closeBrowserHostedPlayback, close)
                .environment(\.resizablePlaybackHost, returnGeometry?.scene)
                .modifier(VPCinematicAppearanceModifier())
                .transition(.identity)
            }
        }
        .background(PlayerWindowSceneAccessor(windowScene: $browserScene).frame(width: 0, height: 0))
        .onChange(of: browserScene, initial: true) { _, scene in
            guard playback.request == nil else { return }
            scene?.requestGeometryUpdate(PlayerWindowGeometryPreferences.browser())
        }
    }

    private func start(_ request: PlayerSessionRequest, windowID: UUID) -> Bool {
        let wasEmpty = playback.request == nil
        guard playback.present(request, claimOrigin: {
            appState.claimRetainedBrowserOrigin(windowID: windowID, sessionID: request.id)
        }) else { return false }
        if wasEmpty {
            if let scene = browserScene, let size = (scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first)?.bounds.size,
               size.width > 0, size.height > 0 {
                returnGeometry = (ObjectIdentifier(scene), size)
            }
            browserScene?.requestGeometryUpdate(PlayerWindowGeometryPreferences.hostedPlayer())
            PlaybackTrace.emit("player mounted in original browser scene")
        }
        return true
    }

    private func close(_ sessionID: UUID) {
        guard playback.unmount(sessionID: sessionID) else { return }
        if let scene = browserScene {
            let previous = returnGeometry.flatMap { $0.scene == ObjectIdentifier(scene) ? $0.size : nil }
            scene.requestGeometryUpdate(PlayerWindowGeometryPreferences.browser(size: previous))
        }
        returnGeometry = nil
        PlaybackTrace.emit("player unmounted from original browser scene")
    }
}
#endif

/// One player session, wherever it is mounted: in the browser's own window
/// (the usual case) or in a player window. What every mount needs belongs
/// here; the dock's language was once set only on the player window, so the
/// hosted player always spoke English.
struct PlayerSessionWindowContent: View {
    let request: PlayerSessionRequest
    let activeSession: PlayerSessionRequest?
    let contentRevision: UInt64
    @State private var sceneSession: PlayerSceneSessionState

    init(request: PlayerSessionRequest, activeSession: PlayerSessionRequest?, contentRevision: UInt64) {
        self.request = request
        self.activeSession = activeSession
        self.contentRevision = contentRevision
        _sceneSession = State(initialValue: PlayerSceneSessionState(requestID: request.id, activeSession: activeSession))
    }

    var body: some View {
        Group {
            if let resolved = sceneSession.resolve(activeSession: activeSession) {
                // Retain only the already-resolved in-memory request, never the
                // redacted scene value. Nothing here enters restoration storage.
                PlayerView(
                    stream: resolved.stream,
                    availableStreams: resolved.availableStreams,
                    mediaTitle: resolved.mediaTitle,
                    mediaId: resolved.mediaId,
                    imdbId: resolved.imdbId,
                    tmdbId: resolved.tmdbId,
                    episodeId: resolved.episodeId,
                    nextEpisode: resolved.nextEpisode,
                    sessionID: resolved.id,
                    sessionRequest: resolved
                )
            } else {
                RestoredPlayerUnavailableView(request: request)
            }
        }
        .modifier(PlayerLanguageHost())
        .onChange(of: activeSession?.id, initial: true) { _, _ in
            sceneSession.retain(activeSession)
        }
        .onChange(of: contentRevision) { _, _ in
            sceneSession.retain(activeSession)
        }
    }
}
