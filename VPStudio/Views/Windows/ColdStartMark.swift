import SwiftUI

struct ColdStartPolicy {
    enum Mark { case hidden, still, animated }
    static let threshold: Duration = .milliseconds(420)
    static let reveal: TimeInterval = 0.27

    static func mark(waiting: Bool, cold: Bool, elapsed: Duration, reduced: Bool) -> Mark {
        guard waiting, cold, elapsed >= threshold else { return .hidden }
        return reduced ? .still : .animated
    }
}

/// A sibling of Home. The timer never owns the browser's insertion or its work.
struct ColdStartMark: View {
    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cold = true
    @State private var elapsed = Duration.zero

    var body: some View {
        let waiting = RootLaunchOverlayPolicy.shouldShowLaunchOverlay(
            isBootstrapping: appState.isBootstrapping, qaTestScreenRawValue: QARuntimeOptions.testScreenRawValue
        )
        let reduced = reduceMotion || VPAppearanceStore.shared.preferences.motion.reducesMotion(system: reduceMotion)
        let mark = ColdStartPolicy.mark(waiting: waiting, cold: cold, elapsed: elapsed, reduced: reduced)
        ZStack {
            if waiting && cold {
                Color.black.transition(.identity)
                    .task {
                        do { try await Task.sleep(for: ColdStartPolicy.threshold) } catch { return }
                        guard !Task.isCancelled, appState.isBootstrapping else { return }
                        elapsed = ColdStartPolicy.threshold
                    }
            }
            if mark != .hidden {
                artwork
                    .transition(reduced ? .identity : .opacity)
            }
        }
        .animation(reduced ? nil : .easeOut(duration: waiting ? 0.12 : ColdStartPolicy.reveal),
                   value: mark != .hidden)
        .onChange(of: phase) { _, phase in
            if phase == .background { cold = false }
        }
        .allowsHitTesting(false)
    }

    private var artwork: some View {
        ZStack {
            Color.black
            RadialGradient(colors: [.cyan.opacity(0.10), .clear], center: .center, startRadius: 0, endRadius: 260)
            VStack(spacing: 18) {
                Image("VPStudioLogo2026")
                    .resizable().scaledToFit().frame(width: 122, height: 122)
                    .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                Text("VP STUDIO").font(.system(size: 29, weight: .medium)).tracking(7).foregroundStyle(.white)
                Text("CINEMA").font(.caption.weight(.medium)).tracking(5).foregroundStyle(.white.opacity(0.65))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("VP Studio")
        .accessibilityIdentifier("startup.mark")
    }
}
