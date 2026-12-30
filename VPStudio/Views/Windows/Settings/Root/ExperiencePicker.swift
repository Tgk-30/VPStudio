import SwiftUI

/// Capture the displayed scope with the action. A late tap must not target a new profile.
struct ExperienceControl: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let store = state.browsingExperience
        let displayed = store.source
        ExperiencePicker(source: displayed, busy: store.isWorking, failed: store.failed) { choice in
            Task {
                guard !state.isResettingAllData, !state.isSwitchingYAWFViewingProfile else { return }
                if let choice {
                    await store.select(choice, from: displayed, settings: state.settingsManager, client: state.yawfStreamClient)
                } else {
                    await store.load(state.settingsManager, client: state.yawfStreamClient, retry: true)
                }
            }
        }
    }
}

struct ExperiencePicker: View {
    let source: BrowsingExperienceStore.Source
    let busy: Bool
    let failed: Bool
    let choose: (BrowsingExperience?) -> Void

    private var scope: String {
        switch source {
        case .loading: "Loading preferences…"
        case .unavailable: "Couldn’t read your preference. No changes were made here."
        case .local: "On this device"
        case .shared(nil): "Load your YAWF profile to check its setting."
        case .shared(let viewer?):
            viewer.canChange ? "Shared with \(viewer.viewer.displayName)’s YAWF profile" :
                "Set by \(viewer.viewer.displayName)’s YAWF profile · \(viewer.simpleMode ? "Simple" : "Advanced")"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.normal) {
                    heading.fixedSize(horizontal: true, vertical: true)
                    Spacer(minLength: VPSpace.normal)
                    controls.fixedSize(horizontal: true, vertical: true)
                }
                VStack(alignment: .leading, spacing: VPSpace.snug) {
                    heading
                    controls
                }
            }
            if source.editable {
                Text(source.mode == .simple ?
                     "Switch to Advanced for Calendar, AI, server tools and source filters." :
                     "Switch to Simple to hide Calendar, AI, server tools and source filters. Your saved limits still apply.")
                    .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, textColumn)
            }
            if failed {
                Label("Couldn’t confirm this setting. Check your connection and try again.", systemImage: "exclamationmark.circle")
                    .font(VPFont.caption).foregroundStyle(VPColor.warning)
                    .padding(.leading, textColumn)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // A row's columns (`VPRowMetrics`) inside a section card's padding, so this card's
        // icon and text line up with the destinations listed under it.
        .padding(.horizontal, VPSpace.tight + VPRowMetrics.horizontalPadding)
        .padding(.vertical, VPSpace.normal)
        .accessibilityElement(children: .contain)
    }

    /// From this card's content edge to its text: past the icon's column.
    private var textColumn: CGFloat { VPRowMetrics.iconSide + VPRowMetrics.iconSpacing }

    private var heading: some View {
        HStack(spacing: VPRowMetrics.iconSpacing) {
            Image(systemName: "dial.medium")
                .font(.system(size: VPRowMetrics.iconPointSize, weight: .semibold))
                .foregroundStyle(VPColor.textSecondary)
                .frame(width: VPRowMetrics.iconSide, height: VPRowMetrics.iconSide)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Experience").font(VPFont.title2)
                Text(scope).font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var controls: some View {
        if busy {
            ProgressView().accessibilityLabel("Checking experience")
        } else if source.editable {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.snug) { choices }.fixedSize(horizontal: true, vertical: true)
                VStack(alignment: .leading, spacing: VPSpace.snug) { choices }
            }
        } else if source == .unavailable || source == .shared(nil) {
            Button(source == .unavailable ? "Try Again" : "Load Profile") { choose(nil) }
                .buttonStyle(VPButtonStyle(kind: .secondary))
        }
    }

    private var choices: some View {
        ForEach(BrowsingExperience.allCases, id: \.self) { mode in
            let selected = source.mode == mode
            Button { choose(mode) } label: {
                Label(mode == .simple ? "Simple" : "Advanced",
                      systemImage: selected ? "checkmark.circle.fill" : "circle")
                    .frame(minHeight: VPSpace.minTapTarget)
            }
            .buttonStyle(VPButtonStyle(kind: selected ? .selected : .secondary))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("settings.experience." + mode.rawValue)
        }
    }
}
