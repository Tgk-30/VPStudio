import SwiftUI

struct LibraryViewingStatsSheet: View {
    var load: () async throws -> LibraryViewingStats

    @State private var phase: Phase = .loading
    @State private var refreshID = UUID()

    private enum Phase {
        case loading
        case loaded(LibraryViewingStats)
        case unavailable
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                Group {
                    switch phase {
                    case .loading:
                        ProgressView("Loading viewing stats")
                            .frame(maxWidth: .infinity)
                    case .loaded(let stats):
                        LibraryViewingStatsContent(stats: stats)
                    case .unavailable:
                        ContentUnavailableView {
                            Label("Viewing Stats Unavailable", systemImage: "chart.bar")
                        } description: {
                            Text("Your saved activity couldn’t be read.")
                        } actions: {
                            Button("Try Again") {
                                phase = .loading
                                refreshID = UUID()
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                .frame(maxWidth: 660, alignment: .leading)
                .padding(VPSpace.roomy)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Viewing Stats")
            #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    VPDismissButton("Done").buttonStyle(VPBarButtonStyle(isText: true))
                }
            }
        }
        .task(id: refreshID) {
            let requestedID = refreshID
            do {
                let stats = try await load()
                guard !Task.isCancelled, requestedID == refreshID else { return }
                phase = .loaded(stats)
            } catch {
                guard !Task.isCancelled, requestedID == refreshID else { return }
                phase = .unavailable
            }
        }
        .onBrowserWatchHistoryChange { refreshID = UUID() }
        .onReceive(NotificationCenter.default.publisher(for: .tasteProfileDidChange)) { _ in refreshID = UUID() }
    }
}

struct LibraryViewingStatsContent: View {
    let stats: LibraryViewingStats

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.roomy) {
            if stats.entryCount == 0 {
                ContentUnavailableView(
                    "No Viewing History Yet",
                    systemImage: "clock",
                    description: Text("Saved movie and episode progress will appear here.")
                )
            } else {
                VPPageHeading(title: "Your viewing activity", subtitle: LibraryViewingStatsLabels.entries(stats))

                metric("Estimated Watch Time", value: LibraryViewingStatsLabels.duration(stats.estimatedSeconds),
                       symbol: "clock", emphasized: true)

                if dynamicTypeSize.isAccessibilitySize {
                    LazyVGrid(columns: metricColumns, alignment: .leading, spacing: VPSpace.normal) { summary }
                } else {
                    // Equal heights, whichever tile has the longest label.
                    HStack(alignment: .top, spacing: VPSpace.normal) { summary }
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("Watch time is estimated from saved positions and completed runtimes, not measured screen time.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !stats.topGenres.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: VPSpace.normal) {
                    VPPageHeading(
                        title: "Genres You Rate Highly",
                        subtitle: "From recent ratings and locally saved title details."
                    )
                    ForEach(stats.topGenres) { genre in
                        VStack(alignment: .leading, spacing: VPSpace.snug) {
                            ViewThatFits(in: .horizontal) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(genre.name).fixedSize(horizontal: true, vertical: false)
                                    Spacer(minLength: VPSpace.normal)
                                    Text(titleCountLabel(genre.count))
                                }
                                VStack(alignment: .leading, spacing: VPSpace.snug) {
                                    Text(genre.name)
                                    Text(titleCountLabel(genre.count))
                                }
                            }
                            ProgressView(value: Double(genre.count), total: Double(stats.topGenres.first?.count ?? 1))
                                .tint(VPColor.accent)
                                .accessibilityHidden(true)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(genre.name)
                        .accessibilityValue(titleCountLabel(genre.count))
                    }
                }
            } else if stats.entryCount > 0 {
                Text("Genre rankings appear when positively rated titles have genre details saved on this device.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var metricColumns: [GridItem] {
        dynamicTypeSize.isAccessibilitySize
            ? [GridItem(.flexible())]
            : [GridItem(.adaptive(minimum: 156), spacing: VPSpace.normal, alignment: .topLeading)]
    }

    @ViewBuilder private var summary: some View {
        metric("Marked Complete", value: stats.completionRate.formatted(.percent.precision(.fractionLength(0))),
               detail: "\(stats.completedCount.formatted()) of \(stats.entryCount.formatted())", symbol: "checkmark.circle")
        metric("Current Streak", value: LibraryViewingStatsLabels.days(stats.streakDays),
               detail: stats.streakDays == 0 ? "No active streak" : (stats.watchedToday ? "Includes today" : "Last active yesterday"),
               symbol: "calendar.badge.clock")
        metric("Active Days", value: stats.activeDays.formatted(), symbol: "calendar")
    }

    private func metric(
        _ title: String,
        value: String,
        detail: String? = nil,
        symbol: String,
        emphasized: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(value)
                .font(emphasized ? .largeTitle.weight(.semibold) : .title2.weight(.semibold))
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            if let detail {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: emphasized ? 100 : 75, maxHeight: .infinity, alignment: .topLeading)
        .padding(VPSpace.normal)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: VPRadius.card))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue([value, detail].compactMap { $0 }.joined(separator: ", "))
    }

    private func titleCountLabel(_ count: Int) -> String {
        count == 1 ? "1 title" : "\(count.formatted()) titles"
    }
}

enum LibraryViewingStatsLabels {
    static func entries(_ stats: LibraryViewingStats) -> String {
        if stats.isHistoryLimited { return "Latest \(stats.entryCount.formatted()) saved entries" }
        return stats.entryCount == 1 ? "1 saved entry" : "\(stats.entryCount.formatted()) saved entries"
    }

    static func duration(_ seconds: TimeInterval) -> String {
        if seconds == 0 { return "0 min" }
        if seconds < 60 { return "Less than 1 min" }
        return Duration.seconds(Int(seconds)).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }

    static func days(_ count: Int) -> String {
        count == 1 ? "1 day" : "\(count.formatted()) days"
    }
}
