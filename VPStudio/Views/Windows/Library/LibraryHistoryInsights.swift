import SwiftUI

enum LibraryViewingStatsPreference {
    static let storageKey = "library.showViewingStats"
    static let defaultValue = false

    static func shouldLoad(enabled: Bool, isHistory: Bool, isFiltering: Bool, canRead: Bool) -> Bool {
        enabled && isHistory && !isFiltering && canRead
    }
}

struct LibraryViewingStatsPreferenceToggle: View {
    @Binding var enabled: Bool

    var body: some View {
        Toggle(isOn: $enabled) {
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                Text("Show Viewing Stats in History")
                    .font(VPFont.label)
                Text("Show estimated watch time, completion, and your current streak above History, using activity saved on this device.")
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(minHeight: VPSpace.minTapTarget)
        .accessibilityIdentifier("appearance.library.viewingStats")
    }
}

/// An optional read. It never owns History’s page, query, or scroll position.
@Observable @MainActor
final class LibraryHistoryInsightsLoader {
    enum Phase: Equatable {
        case idle
        case reading(LibraryViewingStats?)
        case ready(LibraryViewingStats)
        case unavailable(LibraryViewingStats?)

        var lastRead: LibraryViewingStats? {
            switch self {
            case .idle: nil
            case let .reading(stats), let .unavailable(stats): stats
            case let .ready(stats): stats
            }
        }
    }

    private(set) var phase: Phase = .idle
    @ObservationIgnored private var generation: UInt64 = 0

    func read(_ load: () async throws -> LibraryViewingStats) async {
        guard !Task.isCancelled else { return }
        generation &+= 1
        let ticket = generation
        let previous = phase.lastRead
        phase = .reading(previous)
        do {
            let stats = try await load()
            guard !Task.isCancelled, ticket == generation else { return }
            phase = .ready(stats)
        } catch {
            guard !Task.isCancelled, ticket == generation else { return }
            phase = .unavailable(previous)
        }
    }

    func invalidate() {
        generation &+= 1
        phase = .idle
    }
}

struct LibraryHistoryInsights: View {
    let phase: LibraryHistoryInsightsLoader.Phase
    let onDetails: () -> Void
    let onRetry: () -> Void

    var body: some View {
        switch phase {
        case .idle:
            EmptyView()
        case .reading(nil):
            ProgressView("Loading viewing stats…")
                .font(.subheadline)
                .padding(.vertical, VPSpace.tight)
        case let .reading(stats?), let .ready(stats):
            if stats.entryCount > 0 {
                LibraryHistoryInsightsCard(stats: stats, onDetails: onDetails)
            }
        case .unavailable(let previous):
            VStack(alignment: .leading, spacing: VPSpace.snug) {
                if let previous, previous.entryCount > 0 {
                    LibraryHistoryInsightsCard(stats: previous, onDetails: onDetails)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: VPSpace.normal) {
                        failureMessage(previous).fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                        retry
                    }
                    VStack(alignment: .leading, spacing: VPSpace.snug) {
                        failureMessage(previous)
                        retry
                    }
                }
            }
        }
    }

    private func failureMessage(_ previous: LibraryViewingStats?) -> some View {
        Label((previous?.entryCount ?? 0) > 0 ? "Viewing stats couldn’t refresh" : "Viewing stats are unavailable",
              systemImage: "exclamationmark.circle")
            .font(.subheadline)
            .foregroundStyle(VPColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var retry: some View {
        Button("Retry Stats", systemImage: "arrow.clockwise", action: onRetry)
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .accessibilityIdentifier("library.history.stats.retry")
    }
}

struct LibraryHistoryInsightsCard: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let stats: LibraryViewingStats
    let onDetails: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: VPSpace.normal) {
                    heading.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    breakdownButton.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: VPSpace.snug) {
                    heading
                    breakdownButton
                }
            }

            let layout = textSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.tight))
                : AnyLayout(HStackLayout(alignment: .top, spacing: VPSpace.tight))
            layout {
                metric("Estimated watch time", value: LibraryViewingStatsLabels.duration(stats.estimatedSeconds), icon: "clock")
                metric("Marked complete", value: stats.completionRate.formatted(.percent.precision(.fractionLength(0))),
                       icon: "checkmark.circle")
                metric("Current streak", value: LibraryViewingStatsLabels.days(stats.streakDays), icon: "calendar.badge.clock")
            }

            if let genre = stats.topGenres.first {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: VPSpace.snug) {
                        topGenreLabel
                        Text(genre.name).font(.subheadline.weight(.semibold))
                    }
                    VStack(alignment: .leading, spacing: VPSpace.micro) {
                        topGenreLabel
                        Text(genre.name).font(.subheadline.weight(.semibold))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(.rest, cornerRadius: VPRadius.card)
        .accessibilityIdentifier("library.history.stats.summary")
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Label("Viewing Stats", systemImage: "chart.bar")
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(LibraryViewingStatsLabels.entries(stats))
                .font(.caption)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var breakdownButton: some View {
        Button("View Breakdown", systemImage: "arrow.up.right", action: onDetails)
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .accessibilityIdentifier("library.history.stats.breakdown")
    }

    private var topGenreLabel: some View {
        Text("Most liked genre").font(.subheadline).foregroundStyle(VPColor.textSecondary)
    }

    private func metric(_ name: String, value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            Label(name, systemImage: icon)
                .font(.caption.weight(.medium))
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(VPSpace.tight)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(VPColor.contentPlane.opacity(0.68), in: RoundedRectangle(cornerRadius: VPRadius.control))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(value)
    }
}
