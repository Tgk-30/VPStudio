import SwiftUI

struct YAWFSavedStartChoice: View {
    let start: PlayerResumeChoice
    let isOpening: Bool
    let identifier: String
    let changeStart: (PlayerResumeChoice) -> Void

    var body: some View {
        let restarts = start == .startOver
        if restarts {
            Text("Starts from the beginning. Choosing a version won’t reset your saved position.")
                .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        Button(restarts ? "Resume Instead" : "Start Over Instead",
               systemImage: restarts ? "play" : "backward.end") {
            changeStart(restarts ? .resume : .startOver)
        }
        .buttonStyle(VPButtonStyle(kind: .secondary))
        .disabled(isOpening)
        .accessibilityIdentifier(identifier)
    }
}

/// The same scan-and-select layout for Next Episode and an exact Resume.
/// A ready version describes server availability, not guaranteed decoding.
struct YAWFReadyVersionsView: View {
    enum Action: String { case play = "Play", resume = "Resume" }

    let versions: YAWFReadyVersions
    let action: Action
    var isOpening = false
    var openingSourceID: TorrentResult.ID? = nil
    var retry: (() -> Void)? = nil
    let choose: (TorrentResult) -> Void

    var body: some View {
        if versions.choices.isEmpty && versions.hiddenByFilters == 0 && versions.hasUnverifiedCacheHint {
            VPStateCard(systemImage: "clock",
                title: "Instant playback isn’t confirmed",
                message: "YAWF found a copy but can’t confirm it will start right away. To allow a transfer, open Versions on the title and choose Wait & Play.",
                actionTitle: retry == nil ? nil : "Check Again", action: retry)
        } else if versions.choices.isEmpty {
            VPStateCard(systemImage: "play.slash",
                title: versions.hiddenByFilters > 0 ? "No versions match your filters" : "No ready sources",
                message: versions.filterMessage.map { "\($0) Review your limits in Playback settings." }
                    ?? "This title isn’t ready to stream. No download was started.",
                actionTitle: retry == nil ? nil : "Check Again", action: retry)
        } else {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                VPSectionHeader(title: "Ready to stream", systemImage: "film.stack")
                    .accessibilityAddTraits(.isHeader)
                if let message = versions.filterMessage {
                    Text(message).font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("yawf.ready.filteredCount")
                }
                VPCard(elevation: .rest, padding: 0) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(versions.choices.enumerated()), id: \.element.id) { index, source in
                            if index > 0 { Divider().padding(.horizontal, VPSpace.normal) }
                            YAWFReadyVersionRow(source: source, action: action, isOpening: openingSourceID == source.id) {
                                choose(source)
                            }
                            .disabled(isOpening)
                        }
                    }
                }
            }
        }
    }
}

private struct YAWFReadyVersionRow: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let source: TorrentResult
    let action: YAWFReadyVersionsView.Action
    let isOpening: Bool
    let choose: () -> Void

    private var format: String {
        source.qualityBadge.isEmpty ? "Format not listed" : source.qualityBadge
    }

    private var fileDetails: String {
        [source.sizeBytes > 0 ? source.sizeString : nil,
         source.readyPlaybackServiceName.flatMap(DebridServiceType.init(rawValue:))?.displayName]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private var facts: String { fileDetails.isEmpty ? format : "\(format) · \(fileDetails)" }

    var body: some View {
        Button(action: choose) {
            Group {
                if textSize.isAccessibilitySize {
                    stacked
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: VPSpace.normal) {
                            metadata.frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
                            actionLabel.fixedSize(horizontal: true, vertical: false)
                        }
                        stacked
                    }
                }
            }
            .padding(VPSpace.normal)
            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
        .accessibilityLabel("\(action.rawValue) \(source.title)")
        .accessibilityValue(isOpening ? "Opening" : facts)
        .accessibilityIdentifier("yawf.ready.version")
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text(source.title).font(VPFont.rowTitle).foregroundStyle(VPColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Group {
                if textSize.isAccessibilitySize {
                    Text(format)
                    if !fileDetails.isEmpty { Text(fileDetails) }
                } else {
                    Text(facts)
                }
            }
            .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.leading)
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) { metadata; actionLabel }
    }

    private var actionLabel: some View {
        Label(isOpening ? "Opening…" : action.rawValue, systemImage: isOpening ? "hourglass" : "play.fill")
            .font(VPFont.caption.weight(.semibold))
            .foregroundStyle(VPColor.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, VPSpace.snug).padding(.vertical, VPSpace.tight)
            .background(.white.opacity(0.12), in: VPPillShape())
    }
}
