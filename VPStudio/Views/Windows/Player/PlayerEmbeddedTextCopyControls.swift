import SwiftUI

enum PlayerSubtitleSelectionPresentation: Equatable {
    enum Origin: String, Equatable {
        case embedded = "Embedded track"
        case direct = "Source track"
        case loaded = "Loaded text"
    }

    case off
    case noTrack
    case track(String, Origin)
    case semanticTrack(PlayerTitlePreferences.Track, Origin)

    var title: String {
        switch self {
        case .off: "Off"
        case .noTrack: "No track selected"
        case .track(let title, _): title
        case .semanticTrack(let track, _): PlayerTrackNamePolicy.subtitleTitle(track)
        }
    }

    var origin: Origin? {
        switch self {
        case .track(_, let origin), .semanticTrack(_, let origin): origin
        case .off, .noTrack: nil
        }
    }

    var displayTitle: String {
        guard case .semanticTrack(let track, _) = self else { return title }
        return PlayerTrackNamePolicy.subtitleTitle(track.name, language: track.preferredLanguageIdentifier,
            includesVariant: false)
    }

    var displayDetail: String? {
        guard case .semanticTrack(let track, let origin) = self else { return origin?.rawValue }
        return (PlayerTrackNamePolicy.subtitleDetails(language: track.preferredLanguageIdentifier,
            role: track.role, title: displayTitle) + [origin.rawValue]).joined(separator: " · ")
    }

    var canTurnOff: Bool { self != .off }
}

struct PlayerSubtitleSelectionSummary: View {
    let selection: PlayerSubtitleSelectionPresentation
    let turnOff: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                identity(wraps: false)
                Spacer(minLength: 0)
                turnOffButton
            }
            VStack(alignment: .leading, spacing: 8) {
                identity(wraps: true)
                turnOffButton
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func identity(wraps: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: selection.origin == nil ? "captions.bubble" : "captions.bubble.fill")
                .foregroundStyle(selection.origin == nil ? VPColor.textPrimary : VPColor.info)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(selection.displayTitle)
                    .font(.title3.weight(.semibold))
                    .lineLimit(wraps ? 3 : 1)
                if let detail = selection.displayDetail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .fixedSize(horizontal: !wraps, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Selected subtitle")
        .accessibilityValue([selection.title, selection.origin?.rawValue].compactMap { $0 }.joined(separator: ", "))
        .accessibilityIdentifier("player.subtitles.activeTrack")
    }

    @ViewBuilder private var turnOffButton: some View {
        if selection.canTurnOff {
            Button("Turn Off", action: turnOff)
                .buttonStyle(.bordered)
                .fixedSize()
                .accessibilityHint("Stops showing subtitles without closing this menu.")
                .accessibilityIdentifier("player.subtitles.turnOff")
        }
    }
}

struct PlayerSubtitleTrackEmptyNotice: View {
    let canFindOnline: Bool
    let showsFileAction: Bool

    var detail: String? {
        switch (canFindOnline, showsFileAction) {
        case (true, true): "Find subtitles online or open a subtitle file."
        case (true, false): "Find subtitles online."
        case (false, true): "Open a subtitle file to add captions."
        case (false, false): nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text("No subtitle tracks are listed")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if let detail {
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("player.subtitles.emptyTracks")
    }
}

struct PlayerEmbeddedTextCopyControls: View {
    enum Phase { case ready(String?), copying, added }
    let phase: Phase
    let add: () -> Void
    let cancel: () -> Void
    let use: () -> Void
    var adjustTiming: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch phase {
            case .ready(let error):
                timingButton
                Button("Add Text Copy", systemImage: "text.badge.plus", action: add)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("player.subtitles.embedded.addCopy")
                Text(adjustTiming == nil ? "Adjust a copy without changing the original."
                     : "Timing uses a copy. The original subtitle and video are unchanged.")
                    .font(.callout).foregroundStyle(VPColor.textSecondary)
                if let error {
                    Text(error).font(.callout).foregroundStyle(VPColor.textSecondary)
                        .accessibilityIdentifier("player.subtitles.embedded.copyError")
                }
            case .copying:
                ProgressView("Reading timed captions…")
                Button("Cancel Copy", role: .cancel, action: cancel)
                    .buttonStyle(.bordered)
            case .added:
                timingButton
                Button("Use Text Copy", systemImage: "text.bubble", action: use)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("player.subtitles.embedded.useCopy")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var timingButton: some View {
        if let adjustTiming {
            Button(action: adjustTiming) {
                Label("Adjust Subtitle Timing", systemImage: "clock.arrow.2.circlepath")
                    .frame(minHeight: VPSpace.minTapTarget)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityHint("Uses a copy of the selected track without restarting playback.")
            .accessibilityIdentifier("player.subtitles.embedded.adjustTiming")
        }
    }
}

/// A timing shortcut and a plain copy use the same bounded installation
/// transaction. Neither can publish after its sheet, source or track retires.
@MainActor
enum PlayerEmbeddedTextCopyOperation {
    /// `useCopy` selects the copy without opening timing (a saved title delay
    /// restored on open).
    enum Intent { case addOnly, adjustTiming, useCopy }

    static func perform(intent: Intent, ownsRequest: () -> Bool, existing: () -> Int?,
                        hasSpace: () -> Bool, prepare: () async throws -> SubtitleCueTimeline,
                        install: (SubtitleCueTimeline) throws -> Int, useForTiming: (Int) -> Void) async throws {
        func checkOwnership() throws {
            try Task.checkCancellation()
            guard ownsRequest() else { throw CancellationError() }
        }
        try checkOwnership()
        let id: Int
        if let loaded = existing() {
            id = loaded
        } else {
            guard hasSpace() else { throw ExternalSubtitlePreparationError.trackLibraryFull }
            let timeline = try await prepare()
            try checkOwnership()
            id = try install(timeline)
        }
        try checkOwnership()
        if intent != .addOnly { useForTiming(id) }
    }
}
