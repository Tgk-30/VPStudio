import SwiftUI

struct PlayerFailureDetailsView: View {
    let content: PlayerFailureDetailsContent
    var playbackSettings: SettingsManager? = nil
    var refusedRetryMode: PlayerPlaybackMode? = nil
    var onRetryPlayback: (() -> Void)? = nil
    @State private var isShowingPlaybackEngine = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    #if os(visionOS)
                    if playbackSettings != nil {
                        Button {
                            isShowingPlaybackEngine = true
                        } label: {
                            Label("Playback Engine Settings", systemImage: "gearshape")
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .accessibilityIdentifier("player.failureDetails.engineSettings")
                    }
                    #endif
                    PlayerFailureDetailsText(content: content)
                }
                .padding(24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(.black.opacity(0.88))
            .navigationTitle("Playback details")
            #if os(visionOS)
            .keptDestination(isPresented: $isShowingPlaybackEngine) {
                if let playbackSettings {
                    PlayerPlaybackEngineInlineSettings(settings: playbackSettings, refusedRetryMode: refusedRetryMode,
                                                       onRetryPlayback: onRetryPlayback)
                }
            }
            #if DEBUG && targetEnvironment(simulator)
            .task {
                guard PlayerEngineRecoverySimulatorQA.isEnabled, playbackSettings != nil,
                      await PlayerEngineRecoverySimulatorQA.wait(until: {
                          PlayerEngineRecoverySimulatorQA.marker("open-engine-settings")
                      }) else { return }
                isShowingPlaybackEngine = true
            }
            #endif
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    VPDismissButton("Done").buttonStyle(VPBarButtonStyle(isText: true))
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("player.failureDetails.done")
                }
            }
        }
        .preferredColorScheme(.dark)
        .frame(minWidth: 360, idealWidth: 560, minHeight: 400, idealHeight: 600)
    }
}

struct PlayerFailureDetailsText: View {
    let content: PlayerFailureDetailsContent

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(content.title).font(.title2.weight(.semibold))
            if let summary = content.summary {
                Text(summary)
                    .font(.body)
                    .accessibilityIdentifier("player.failureDetails.summary")
            }
            if let reason = content.reason {
                VStack(alignment: .leading, spacing: 8) {
                    Text("What happened").font(.headline)
                    Text(reason)
                        .font(.body)
                        .accessibilityIdentifier("player.failureDetails.reason")
                }
            }
        }
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.white)
    }
}
