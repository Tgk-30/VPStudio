#if os(visionOS)
import SwiftUI

enum PlayerPlaybackEngineSettingsContext: Equatable {
    case settings, failedVideo, sources, savedResume, viewing

    fileprivate var hasDoneButton: Bool { self == .sources || self == .savedResume || self == .viewing }

    func explanation(activeEngine: PlayerEngineKind?, savedMode: PlayerPlaybackMode?) -> String {
        switch self {
        case .settings: "Choose the default for new videos. Expand doesn’t switch players."
        case .failedVideo: "Save a default, then retry this source from the same position."
        case .sources: "The saved player is used when you open a source."
        case .savedResume: "Save a default, then tap Done and Retry Resume to open the saved copy."
        case .viewing:
            switch (activeEngine, savedMode) {
            case (.ksPlayer?, .apple?):
                "\(PlayerPlaybackMode.apple.title) is already your default. Go back to Viewing for this video’s options."
            case (.ksPlayer?, .ksPlayerDirect?):
                "Changing to \(PlayerPlaybackMode.apple.title) may reopen this video at the same position if the source is supported."
            default:
                "The default is used for new videos. Expand doesn’t switch players."
            }
        }
    }

    func allowsReselectingSavedMode(afterSaveError: Bool) -> Bool {
        self != .viewing || afterSaveError
    }
}

/// Shows the confirmed saved choice. Selecting an engine never starts this video.
struct PlayerPlaybackEngineSettingsContent: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.colorScheme) private var colorScheme
    let preference: PlayerPlaybackModePreference
    var context: PlayerPlaybackEngineSettingsContext = .settings
    var activeEngine: PlayerEngineKind? = nil
    let onReload: () -> Void
    let onSelect: (PlayerPlaybackMode) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            if context == .viewing {
                PlayerViewingEngineReadout(route: .init(active: activeEngine, savedDefault: preference.mode))
            }
            Text(context.explanation(activeEngine: activeEngine, savedMode: preference.mode))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if preference.isSaving {
                ProgressView("Saving the default player…")
            } else if preference.isLoading {
                ProgressView("Checking the saved default…")
            }
            if let errorMessage = preference.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                if preference.mode == nil {
                    Button("Retry Loading Playback Engine", action: onReload)
                }
            }
            if context == .settings, !textSize.isAccessibilitySize {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: VPSpace.snug) {
                        ForEach(PlayerPlaybackMode.allCases) { mode in
                            choice(mode).frame(minWidth: 300)
                        }
                    }
                    stackedChoices
                }
            } else {
                stackedChoices
            }
            if preference.mode == .ksPlayerDirect && context == .settings {
                Text("Spatial (MV-HEVC) video plays in 3D in VPStudio Player too. 180° and 360° video still need \(PlayerPlaybackMode.apple.title).")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .environment(\.colorScheme, context == .failedVideo ? .dark : colorScheme)
    }

    private var stackedChoices: some View {
        VStack(spacing: VPSpace.normal) {
            ForEach(PlayerPlaybackMode.allCases) { mode in
                choice(mode)
            }
        }
    }

    private func choice(_ mode: PlayerPlaybackMode) -> some View {
        let selected = preference.mode == mode
        let isApple = mode == .apple
        let card = PlayerPlaybackModeCard.lines(for: mode)
        let isReadOnly = selected && !context.allowsReselectingSavedMode(afterSaveError: preference.errorMessage != nil)
        let face = VStack(alignment: .leading, spacing: VPSpace.tight) {
            HStack(alignment: .firstTextBaseline, spacing: VPSpace.tight) {
                Image(systemName: isApple ? "play.rectangle" : "slider.horizontal.3")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityHidden(true)
                Text(mode.title)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if selected {
                    Text("Default")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VPNavSelectionStyle.tick)
                    Image(systemName: "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(VPNavSelectionStyle.tick)
                        .accessibilityHidden(true)
                }
            }
            // What it is for, then its limit, quieter. No badge and no warning (journey J47).
            Text(card.purpose)
                .font(.subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            Text(card.limit)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
        .padding(VPSpace.normal)
        .vpSelectableCard(selected: selected)
        .contentShape(RoundedRectangle(cornerRadius: VPRadius.control))
        return Group {
            if isReadOnly {
                // This is a readable confirmation, not a disabled action.
                face.accessibilityElement(children: .ignore)
            } else {
                Button { onSelect(mode) } label: { face }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .disabled(preference.mode == nil || preference.isLoading || preference.isSaving)
            }
        }
        .accessibilityLabel(mode.title)
        .accessibilityValue(selected ? "Default" : (preference.mode == nil ? "Default not confirmed" : "Not selected"))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint("\(card.purpose) \(card.limit)")
        .accessibilityIdentifier("settings.player.mode.\(mode.rawValue)")
    }
}

/// The two default-player cards' lines (journey J47): what each is for, then its limit.
enum PlayerPlaybackModeCard {
    static func lines(for mode: PlayerPlaybackMode) -> (purpose: String, limit: String) {
        switch mode {
        case .ksPlayerDirect: ("Plays everything, 3D included.", "No Apple environments or expanded view.")
        case .apple: ("Apple environments and the expanded view.", "Fewer formats: MP4 and MOV.")
        }
    }
}

struct PlayerPlaybackEngineInlineSettings: View {
    let settings: SettingsManager
    var context: PlayerPlaybackEngineSettingsContext = .failedVideo
    var activeEngine: PlayerEngineKind? = nil
    var refusedRetryMode: PlayerPlaybackMode? = nil
    var onRetryPlayback: (() -> Void)? = nil
    @State private var preference = PlayerPlaybackModePreference()
    #if DEBUG && targetEnvironment(simulator)
    @State private var qaLeave: VPLeaveRequest?
    #endif

    var body: some View {
        ScrollView {
            PlayerPlaybackEngineSettingsContent(preference: preference, context: context,
                activeEngine: activeEngine, onReload: { Task { await load() } }, onSelect: save)
                .padding(24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(context == .failedVideo ? .black.opacity(0.88) : .clear)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if context == .failedVideo, onRetryPlayback != nil {
                PlayerPlaybackEngineRetryBar(preference: preference, refusedMode: refusedRetryMode,
                                             onRetry: retryWithConfirmedEngine)
            }
        }
        .navigationTitle(context == .viewing ? "Default Player" : "Playback Engine")
        .toolbar {
            if context.hasDoneButton {
                ToolbarItem(placement: .cancellationAction) {
                    VPDismissButton("Done", action: closeSourceSettings).buttonStyle(VPBarButtonStyle(isText: true))
                        .modifier(VPBackShortcut(action: closeSourceSettings))
                        .disabled(preference.isSaving)
                        .accessibilityIdentifier("source.engine-settings.done")
                }
            }
        }
        .modifier(VPBackGesture(isActive: context.hasDoneButton, action: closeSourceSettings))
        #if DEBUG && targetEnvironment(simulator)
        .background { VPLeavesPage(request: qaLeave) }
        #endif
        .interactiveDismissDisabled(context.hasDoneButton && preference.isSaving)
        .task {
            await load()
            #if DEBUG && targetEnvironment(simulator)
            await exerciseEngineRecoveryIfRequested()
            await exerciseSourceSettingsIfRequested()
            #endif
        }
        .onReceive(NotificationCenter.default.publisher(for: .playerPlaybackModeDidChange)) { notification in
            guard (notification.object as? SettingsManager) === settings else { return }
            Task { await load() }
        }
    }

    private func load() async {
        await preference.reload(from: settings)
    }

    private func save(_ mode: PlayerPlaybackMode) {
        Task {
            await preference.save(mode, in: settings)
        }
    }

    private func retryWithConfirmedEngine() {
        guard context == .failedVideo, preference.canRetryFailedPlayback,
              PlayerFailureDetailsPolicy.permitsRetry(confirmedMode: preference.mode, refusedMode: refusedRetryMode)
        else { return }
        onRetryPlayback?()
    }

    private func closeSourceSettings(_ dismiss: DismissAction) {
        guard context.hasDoneButton, !preference.isSaving else { return }
        dismiss()
    }

    #if DEBUG && targetEnvironment(simulator)
    private func exerciseSourceSettingsIfRequested() async {
        guard context == .sources, FunctionalSimulatorQA.verifiesDetailPickerEngineShortcut,
              preference.mode == .apple, preference.canRetryFailedPlayback else { return }
        let fromReady = FunctionalSimulatorQA.hasDetailEngineShortcutMarker("from-ready")
        let scope = fromReady ? "ready" : "all"
        PlaybackTrace.emit("QA source engine shortcut presented \(scope)")
        if fromReady {
            guard await PlayerEngineRecoverySimulatorQA.wait(until: {
                FunctionalSimulatorQA.hasDetailEngineShortcutMarker("choose-direct")
            }) else { return }
            save(.ksPlayerDirect)
            guard await PlayerEngineRecoverySimulatorQA.wait(until: {
                preference.mode == .ksPlayerDirect && preference.canRetryFailedPlayback
            }) else { return }
            PlaybackTrace.emit("QA source engine shortcut saved Direct inside settings")
        }
        guard await PlayerEngineRecoverySimulatorQA.wait(until: {
            FunctionalSimulatorQA.hasDetailEngineShortcutMarker("done-" + scope)
        }) else { return }
        guard context.hasDoneButton, !preference.isSaving else { return }
        qaLeave = VPLeaveRequest(after: { PlaybackTrace.emit("QA source engine shortcut Done \(scope)") })
    }

    private func exerciseEngineRecoveryIfRequested() async {
        guard context == .failedVideo, PlayerEngineRecoverySimulatorQA.isEnabled, preference.mode == .apple,
              onRetryPlayback != nil, preference.canRetryFailedPlayback else { return }
        PlaybackTrace.emit("QA failure engine settings ready")
        guard await PlayerEngineRecoverySimulatorQA.wait(until: {
            PlayerEngineRecoverySimulatorQA.marker("choose-direct-engine")
        }) else { return }
        save(.ksPlayerDirect)
        guard await PlayerEngineRecoverySimulatorQA.wait(until: {
            preference.mode == .ksPlayerDirect && preference.canRetryFailedPlayback
        }) else { return }
        PlaybackTrace.emit("QA failure Direct saved without retry")
        guard await PlayerEngineRecoverySimulatorQA.wait(until: {
            PlayerEngineRecoverySimulatorQA.marker("retry-saved-engine")
        }) else { return }
        retryWithConfirmedEngine()
    }
    #endif
}

struct PlayerPlaybackEngineRetryBar: View {
    let preference: PlayerPlaybackModePreference
    var refusedMode: PlayerPlaybackMode? = nil
    let onRetry: () -> Void

    private var needsDifferentEngine: Bool {
        refusedMode != nil && preference.mode == refusedMode
    }

    var canRetry: Bool {
        preference.canRetryFailedPlayback
            && PlayerFailureDetailsPolicy.permitsRetry(confirmedMode: preference.mode, refusedMode: refusedMode)
    }

    var title: String {
        preference.mode.map { "Retry with \($0.title)" } ?? "Retry Video"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            if needsDifferentEngine {
                Text("This copy can’t open in \(refusedMode?.title ?? "the saved player"). Save a different player to retry it.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Button(action: onRetry) {
                    Label(title, systemImage: "arrow.clockwise")
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(VPButtonStyle(kind: .primary))
                .disabled(!canRetry)
                .accessibilityHint("Retries the same source from your saved position.")
                .accessibilityIdentifier("player.failureDetails.retryVideo")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.vertical, VPSpace.normal)
        .background(.regularMaterial)
    }
}

#if DEBUG && targetEnvironment(simulator)
@MainActor
enum PlayerEngineRecoverySimulatorQA {
    static let isEnabled = FunctionalSimulatorQA.isEnabled
        && Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true
        && ProcessInfo.processInfo.environment["VPSTUDIO_QA_FAILURE_ENGINE_RETRY"] == "1"

    static func marker(_ name: String) -> Bool {
        let path = URL.documentsDirectory.appending(path: "QA", directoryHint: .isDirectory)
            .appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: path.path)
    }

    static func wait(until test: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(25)
        while !Task.isCancelled, ContinuousClock.now < deadline {
            if test() { return true }
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return false }
        }
        return false
    }
}
#endif
#endif
