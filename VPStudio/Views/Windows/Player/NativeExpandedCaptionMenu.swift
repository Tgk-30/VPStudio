#if os(visionOS)
import AVFoundation
import SwiftUI

struct NativeExpandedCaptionMenu: Equatable {
    enum Choice: Equatable, Hashable {
        case off
        case option(Int)
    }

    struct Track: Equatable, Identifiable {
        let id: Int
        let title: String
        let origin: String
        let language: String?
        let role: PlayerTitlePreferences.Track.Role?

        init(id: Int, title: String, origin: String, language: String? = nil,
             role: PlayerTitlePreferences.Track.Role? = nil) {
            self.id = id
            self.title = title
            self.origin = origin
            self.language = language
            self.role = role
        }
    }

    let sessionID: UUID
    let tracks: [Track]
    let allowsOff: Bool
    let selection: Choice?

    enum Result: Equatable { case rejected, unchanged, changed }

    struct FilteredTracks {
        let matches: [Track]
        let currentOutsideFilter: Track?
    }

    var offersTrackFilter: Bool { tracks.count >= PlayerTrackFilter.minimumTrackCount }

    func filteredTracks(_ query: String, locale: Locale = .current) -> FilteredTracks {
        let filter = PlayerTrackFilter(query, locale: locale)
        guard filter.isActive else { return .init(matches: tracks, currentOutsideFilter: nil) }
        let matches = tracks.filter { filter.matches(name: $0.title, language: $0.language, role: $0.role) }
        if case let .option(id) = selection, !matches.contains(where: { $0.id == id }) {
            return .init(matches: matches, currentOutsideFilter: tracks.first { $0.id == id })
        }
        return .init(matches: matches, currentOutsideFilter: nil)
    }

    static func tracks(_ entries: [Track]) -> [Track] {
        let labels = Dictionary(grouping: entries, by: \.title)
        return entries.map { track in
            guard let matches = labels[track.title], matches.count > 1,
                  let position = matches.firstIndex(where: { $0.id == track.id }) else { return track }
            return Track(id: track.id, title: "\(track.title) (\(position + 1))", origin: track.origin,
                         language: track.language, role: track.role)
        }
    }

    @MainActor static func snapshot(item: AVPlayerItem, group: AVMediaSelectionGroup, sessionID: UUID,
                                    includes: (AVMediaSelectionOption) -> Bool = { _ in true },
                                    label: (AVMediaSelectionOption) -> (title: String, origin: String)) -> Self {
        let options = group.options
        let available = PlayerNativeTrackInventory.selectableOptions(for: item, group: group)
        // Offsets identify only this immutable group within its menu ID.
        let rows = options.enumerated().compactMap { index, option -> Track? in
            guard available.contains(option), includes(option) else { return nil }
            let label = label(option)
            let name = label.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let language = option.locale?.identifier ?? option.extendedLanguageTag
            let preference = PlayerNativeSubtitlePolicy.track(for: option,
                name: name.isEmpty ? "Subtitle \(index + 1)" : name, language: language)
            let title = PlayerTrackNamePolicy.subtitleTitle(preference)
            return .init(id: index, title: title, origin: label.origin,
                         language: preference.preferredLanguageIdentifier, role: preference.role)
        }
        let selected = item.currentMediaSelection.selectedMediaOption(in: group)
        let selection: Choice?
        if let selected, let index = options.firstIndex(of: selected) { selection = .option(index) }
        else if selected == nil && group.allowsEmptySelection { selection = .off }
        else { selection = nil }
        return .init(sessionID: sessionID, tracks: tracks(rows),
            allowsOff: group.allowsEmptySelection, selection: selection)
    }

    @MainActor static func apply(_ choice: Choice, menuID: UUID, activeMenuID: UUID,
                                 item: AVPlayerItem, group: AVMediaSelectionGroup) -> Result {
        guard menuID == activeMenuID else { return .rejected }
        let option: AVMediaSelectionOption?
        switch choice {
        case .off:
            guard group.allowsEmptySelection else { return .rejected }
            option = nil
        case .option(let index):
            let options = group.options
            guard options.indices.contains(index),
                  PlayerNativeTrackInventory.selectableOptions(for: item, group: group).contains(options[index]) else { return .rejected }
            option = options[index]
        }
        guard item.currentMediaSelection.selectedMediaOption(in: group) != option else { return .unchanged }
        item.select(option, in: group)
        return item.currentMediaSelection.selectedMediaOption(in: group) == option ? .changed : .rejected
    }
}

struct NativeExpandedCaptionFilterScope: Hashable {
    let presentationID: UUID
    let sourceRevision: UUID
}

struct NativeExpandedCaptionStyle {
    enum Availability: Equatable {
        case notReady, selectTrack, webVTT, windowOnly

        static func selected(subtypes: [FourCharCode], authoredWebVTT: Bool) -> Self {
            let known = subtypes.filter { $0 != 0 }
            if !known.isEmpty {
                return known.allSatisfy { $0 == kCMSubtitleFormatType_WebVTT } ? .webVTT : .windowOnly
            }
            return authoredWebVTT ? .webVTT : .windowOnly
        }

        var guidance: String? {
            switch self {
            case .notReady: "Subtitle style isn’t ready for this track yet."
            case .selectTrack: "Choose a subtitle track to see which styling options are available."
            case .windowOnly: "This track doesn’t support VPStudio’s text style in Expanded. Open Subtitle Tools to use it in the movie window."
            case .webVTT: nil
            }
        }
    }

    struct Target: Equatable {
        let presentationID: UUID
        let item: ObjectIdentifier
        let selectionRevision: UInt
        let optionIndex: Int
    }

    let availability: Availability
    var target: Target? = nil

    func admits(_ request: Target) -> Bool {
        availability == .webVTT && target == request
    }
}

struct NativeExpandedCaptionStyleSection<Editor: View>: View {
    let availability: NativeExpandedCaptionStyle.Availability
    @ViewBuilder let editor: () -> Editor

    var body: some View {
        if availability == .webVTT {
            DisclosureGroup("Text Caption Style") {
                editor().padding(.vertical, VPSpace.snug)
            }
            .accessibilityHint("Adjusts the selected WebVTT subtitles.")
        } else if let guidance = availability.guidance {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Text("Text Caption Style")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(guidance)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The filter belongs to the open subtitle page, not a snapshot of its rows.
struct NativeExpandedCaptionFilterPage<Content: View>: View {
    @State private var query = ""
    @ViewBuilder let content: (Binding<String>) -> Content

    var body: some View {
        content($query)
    }
}

struct NativeExpandedCaptionTrackList: View {
    let menu: NativeExpandedCaptionMenu
    @Binding var query: String
    let onSelect: (NativeExpandedCaptionMenu.Choice, UUID) -> Bool
    @State private var selectionFailed = false

    var body: some View {
        let filtered = menu.filteredTracks(query)
        return tracks(filtered)
    }

    private func tracks(_ filtered: NativeExpandedCaptionMenu.FilteredTracks) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text("Subtitle Tracks")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if menu.offersTrackFilter || !query.isEmpty {
                PlayerTrackSearch(query: Binding(get: { query }, set: {
                    query = PlayerTrackFilter.boundedQuery($0)
                }), matchingCount: filtered.matches.count, trackCount: menu.tracks.count)
            }
            if menu.allowsOff {
                choiceRow("Off", detail: nil, choice: .off)
            }
            if let current = filtered.currentOutsideFilter {
                choiceRow(current.title, detail: "Current track · \(current.origin)", choice: .option(current.id))
            }
            LazyVStack(alignment: .leading, spacing: VPSpace.tight) {
                ForEach(filtered.matches) { track in
                    choiceRow(track.title, detail: track.origin, choice: .option(track.id))
                }
            }
            if menu.tracks.isEmpty && !menu.allowsOff {
                Text("No subtitle choices are available for this item.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if selectionFailed {
                Label("Couldn’t change that track. Try again after the video settles.", systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .onChange(of: menu.sessionID) { _, _ in selectionFailed = false }
    }

    private func choiceRow(_ title: String, detail: String?, choice: NativeExpandedCaptionMenu.Choice) -> some View {
        let selected = menu.selection == choice
        return Button {
            selectionFailed = !onSelect(choice, menu.sessionID)
        } label: {
            HStack(alignment: .top, spacing: VPSpace.snug) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? VPColor.success : Color.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: VPSpace.micro) {
                    Text(title).font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(VPSpace.snug)
            .frame(minHeight: VPSpace.minTapTarget)
            .background(VPColor.glassTintRest, in: RoundedRectangle(cornerRadius: VPRadius.control))
            .contentShape(.interaction, RoundedRectangle(cornerRadius: VPRadius.control))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Keep the window-only actions out of AVKit's native track list. The button
/// uses the same collapse transaction as the movie window, not a new player.
struct NativeExpandedSubtitleWindowAction: View {
    let isReturning: Bool
    let didFail: Bool
    let hasUnavailableLoadedTrack: Bool
    let onReturn: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            Text(hasUnavailableLoadedTrack
                 ? "The selected loaded subtitle isn’t available in Expanded for this source."
                 : "Find subtitles, add a file, or adjust timing in the movie window.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if isReturning {
                ProgressView("Returning to the movie window…")
            } else {
                Button(action: onReturn) {
                    Label("Open Subtitle Tools", systemImage: "arrow.down.right.and.arrow.up.left")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityHint("Returns to the movie window.")
                .accessibilityIdentifier("player.expanded.subtitles.return")
            }

            if didFail {
                Text(NativeExpandedSubtitleReturn.failureMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

@MainActor
enum NativeExpandedSubtitleReturn {
    enum Outcome: Equatable { case opened, failed, superseded }

    static let failureMessage = "Couldn’t return to the movie window. Try again."

    static func perform(isCurrent: () -> Bool, canCollapse: () -> Bool,
                        collapse: () async -> Void, isEmbedded: () -> Bool,
                        finishRoomDismissal: () async -> Bool, openTools: () -> Void) async -> Outcome {
        guard !Task.isCancelled, isCurrent(), canCollapse() else { return .superseded }
        await collapse()
        guard !Task.isCancelled, isCurrent() else { return .superseded }
        guard isEmbedded() else { return .failed }
        let roomDismissed = await finishRoomDismissal()
        guard !Task.isCancelled, isCurrent() else { return .superseded }
        guard roomDismissed, isEmbedded() else { return .failed }
        openTools()
        return .opened
    }
}
#endif
