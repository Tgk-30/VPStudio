#if DEBUG && targetEnvironment(simulator)
import Foundation

/// Scripted production-action acceptance, never a hardware-key input substitute.
@MainActor
enum PlayerKeyboardSimulatorQA {
    static func exercise(engine: VPPlayerEngine, isActive: () -> Bool,
                         isReady: () -> Bool, isHelpPresented: () -> Bool,
                         perform: (PlayerKeyboardAction) -> Void,
                         dismissHelp: () -> Void, isNative: () -> Bool) async {
        guard FunctionalSimulatorQA.isEnabled,
              ProcessInfo.processInfo.environment["VPSTUDIO_QA_PLAYER_KEYBOARD_SCRIPT"] == "1" else { return }
        for _ in 0..<400 {
            guard !Task.isCancelled, isActive() else { return }
            if isReady(), engine.isPlaying { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard isReady(), engine.isPlaying, isActive() else { return }
        try? await Task.sleep(for: .seconds(12))
        @MainActor func act(_ action: PlayerKeyboardAction, settle: Double = 4) async -> Bool {
            guard !Task.isCancelled, isActive() else { return false }
            PlaybackTrace.emit("QA scripted shortcut request=\(action)")
            perform(action)
            try? await Task.sleep(for: .seconds(settle))
            guard !Task.isCancelled, isActive() else { return false }
            PlaybackTrace.emit("QA scripted shortcut settled=\(action) time=\(engine.currentTime) playing=\(engine.isPlaying) volume=\(engine.volume)")
            return true
        }
        guard await act(.togglePlayback), !engine.isPlaying else { return }
        let actions: [PlayerKeyboardAction] = [.seekRelative(10), .seekRelative(-5), .seekToFraction(0.5),
                                            .toggleMute, .toggleMute, .changeVolume(-0.1), .changeVolume(0.1)]
        for action in actions {
            guard await act(action) else { return }
        }
        guard await act(.showHelp), isHelpPresented() else { return }
        let clock = engine.currentTime
        let volume = engine.volume
        perform(.togglePlayback)
        perform(.seekRelative(10))
        perform(.toggleMute)
        try? await Task.sleep(for: .seconds(8))
        guard !Task.isCancelled, isActive() else { return }
        PlaybackTrace.emit("QA scripted shortcut helpBlocked=\(isHelpPresented() && !engine.isPlaying && engine.currentTime == clock && engine.volume == volume)")
        dismissHelp()
        try? await Task.sleep(for: .seconds(3))
        guard await act(.togglePlayback, settle: 12) else { return }
        if isNative() {
            guard await act(.seekToFraction(0.25)) else { return }
            guard await act(.expandViewing, settle: 45) else { return }
            let wasPlaying = engine.isPlaying
            perform(.togglePlayback)
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, isActive() else { return }
            PlaybackTrace.emit("QA scripted shortcut nativeOwnershipRetained=\(wasPlaying && engine.isPlaying)")
        }
        PlaybackTrace.emit("QA scripted shortcut journey ended")
    }

    /// Timed handler acceptance; not foreground-input or rendered-pixel proof.
    static func exerciseAutoHideReplay(engine: VPPlayerEngine, isActive: () -> Bool,
                                      isReady: () -> Bool, isControlsVisible: () -> Bool,
                                      perform: (PlayerKeyboardAction) -> Void,
                                      close: () -> Void) async {
        guard FunctionalSimulatorQA.isEnabled,
              ProcessInfo.processInfo.environment["VPSTUDIO_QA_PLAYER_AUTOHIDE_REPLAY"] == "1" else { return }
        var observedInitialPlayback = false
        for _ in 0..<1800 {
            guard !Task.isCancelled, isActive() else { return }
            if !observedInitialPlayback, isReady(), engine.currentTime >= 12, !engine.hasPlaybackEnded {
                observedInitialPlayback = true
                PlaybackTrace.emit("QA autoHide Initial visible=\(isControlsVisible()) playing=\(engine.isPlaying) ended=\(engine.hasPlaybackEnded) time=\(engine.currentTime)")
            }
            if isReady(), engine.hasPlaybackEnded { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard isReady(), engine.hasPlaybackEnded, isActive() else { return }
        PlaybackTrace.emit("QA autoHide EOF visible=\(isControlsVisible()) time=\(engine.currentTime)")
        perform(.togglePlayback)
        try? await Task.sleep(for: .seconds(12))
        guard !Task.isCancelled, isActive() else { return }
        PlaybackTrace.emit("QA autoHide Replay visible=\(isControlsVisible()) playing=\(engine.isPlaying) ended=\(engine.hasPlaybackEnded) time=\(engine.currentTime)")
        guard engine.isPlaying else { return }
        perform(.togglePlayback)
        try? await Task.sleep(for: .seconds(7))
        guard !Task.isCancelled, isActive() else { return }
        PlaybackTrace.emit("QA autoHide Pause visible=\(isControlsVisible()) playing=\(engine.isPlaying) ended=\(engine.hasPlaybackEnded) time=\(engine.currentTime)")
        guard !engine.isPlaying else { return }
        perform(.togglePlayback)
        try? await Task.sleep(for: .seconds(12))
        guard !Task.isCancelled, isActive() else { return }
        PlaybackTrace.emit("QA autoHide Resume visible=\(isControlsVisible()) playing=\(engine.isPlaying) ended=\(engine.hasPlaybackEnded) time=\(engine.currentTime)")
        close()
        PlaybackTrace.emit("QA autoHide production Close requested")
    }

    /// Keep each real transport state mounted until the screenshot is captured.
    static func exerciseFinishedDock(engine: VPPlayerEngine, isActive: () -> Bool,
                                     perform: (PlayerKeyboardAction) -> Void,
                                     close: () -> Void) async {
        guard ProcessInfo.processInfo.environment["VPSTUDIO_QA_PLAYER_FINISHED_DOCK"] == "1",
              Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true,
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let directory = documents.appendingPathComponent("QA", isDirectory: true)

        func awaitState(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<750 {
                guard !Task.isCancelled, isActive() else { return false }
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return false
        }

        func hold(_ stage: String) async -> Bool {
            PlaybackTrace.emit("QA finished dock stage=\(stage) time=\(engine.currentTime) playing=\(engine.isPlaying) ended=\(engine.hasPlaybackEnded)")
            let marker = directory.appendingPathComponent("next-finished-dock-\(stage)")
            return await awaitState { FileManager.default.fileExists(atPath: marker.path) }
        }

        guard await awaitState({ engine.hasPlaybackEnded && !engine.isPlaying }),
              await hold("first-end") else { return }
        perform(.seekToFraction(0.5))
        guard await awaitState({
            !engine.hasPlaybackEnded && !engine.isPlaying && abs(engine.currentTime - engine.duration / 2) < 0.25
        }), await hold("rewind") else { return }

        perform(.togglePlayback)
        guard await awaitState({ engine.isPlaying }) else { return }
        perform(.seekToFraction(0.88))
        guard await awaitState({ engine.hasPlaybackEnded && !engine.isPlaying }),
              await hold("second-end") else { return }
        perform(.togglePlayback)
        guard await awaitState({ !engine.hasPlaybackEnded && engine.isPlaying && (2...8).contains(engine.currentTime) }),
              await hold("replay") else { return }
        close()
    }

}
#endif
