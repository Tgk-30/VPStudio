import SwiftUI

struct SettingsServiceSetupCard: View {
    let review: SettingsServiceReview?
    let failed: Bool
    let onSetup: () -> Void
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onSetup) {
                HStack(spacing: 0) {
                    VPRow("Service setup", subtitle: subtitle, systemImage: "slider.horizontal.3",
                          iconTint: VPColor.textSecondary)
                    Image(systemName: "chevron.forward")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(VPColor.textSecondary)
                        .padding(.trailing, VPSpace.normal)
                        .accessibilityHidden(true)
                }
                .multilineTextAlignment(.leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Service setup")
            .accessibilityValue(accessibilityStatus)
            .accessibilityHint("Opens guided setup.")

            // The count on screen too, not only for VoiceOver (journey J69).
            if let review, !failed {
                Text(Self.countLine(review))
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
                    .padding(.leading, VPRowMetrics.textLeading)
                    .padding(.trailing, VPSpace.normal)
                    .padding(.bottom, VPSpace.tight)
                    .accessibilityIdentifier("settings.serviceSetup.count")
            }

            if failed {
                Button(action: onRetry) {
                    Label("Retry status check", systemImage: "arrow.clockwise")
                        .font(VPFont.body)
                        .frame(minHeight: VPSpace.minTapTarget)
                }
                .buttonStyle(.plain)
                .padding(.leading, VPRowMetrics.textLeading)
                .padding(.trailing, VPSpace.normal)
            } else if let review, !review.warnings.isEmpty {
                SettingsReviewLinks(warnings: review.warnings)
                    .padding(.leading, VPRowMetrics.textLeading)
                    .padding(.trailing, VPSpace.normal)
            }
            // The wizard, named, at the top of Settings (journey J5); Quick Actions keeps its own.
            Button(action: onSetup) {
                Label("Run Setup", systemImage: "wand.and.stars")
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .accessibilityHint("Opens guided setup.")
            .padding(.leading, VPRowMetrics.textLeading)
            .padding(.trailing, VPSpace.normal)
            .padding(.top, VPSpace.snug)
        }
        // The section cards' own padding: this card's icon and everything under its title
        // (the count, what to review, Run Setup) share the columns of the rows below.
        .padding(.horizontal, VPSpace.tight)
    }

    /// The count on screen too, not only for VoiceOver (journey J69): "3 of 5 set up".
    static func countLine(_ review: SettingsServiceReview) -> String { "\(review.configured) of \(review.total) set up" }

    private var accessibilityStatus: String {
        guard let review else { return subtitle }
        let sentence = subtitle.hasSuffix(".") ? subtitle : subtitle + "."
        return "\(sentence) \(review.progressLabel)"
    }

    private var subtitle: String {
        if failed { return "Couldn’t check service status." }
        guard let review else { return "Checking services…" }
        switch review.warnings.count {
        case 0: return "Connect the services you use to find and watch movies."
        case 1: return "1 service to review"
        default: return "\(review.warnings.count) services to review"
        }
    }
}

struct SettingsReviewLinks: View {
    let warnings: [SettingsDestination]

    var body: some View {
        FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) {
            ForEach(warnings) { destination in
                NavigationLink(value: destination) {
                    SettingsReviewLabel(destination: destination)
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("Review \(destination.title)")
                .accessibilityIdentifier("settings.review.\(destination.rawValue)")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct SettingsReviewLabel: View {
    let destination: SettingsDestination

    private var name: String {
        switch destination {
        case .debrid: "Streaming providers"
        case .indexers: "Search providers"
        case .metadata: "Metadata"
        case .ai: "AI"
        default: destination.title
        }
    }

    var body: some View {
        HStack(spacing: VPSpace.tight) {
            Image(systemName: destination.icon).foregroundStyle(VPColor.warning)
            Text(name).fixedSize(horizontal: false, vertical: true)
            Image(systemName: "chevron.forward")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(VPColor.textSecondary)
        }
        .font(VPFont.rowTitle)
        .multilineTextAlignment(.leading)
        .foregroundStyle(VPColor.textPrimary)
        .padding(.horizontal, VPSpace.normal)
        .padding(.vertical, VPSpace.snug)
        .background(VPColor.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
        .frame(minHeight: VPSpace.minTapTarget)
        .contentShape(Rectangle())
    }
}
