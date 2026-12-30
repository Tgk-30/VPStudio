import SwiftUI
import UniformTypeIdentifiers
import Observation

struct PlayerLoadedSubtitleLibraryView: View {
    let removals: [PlayerLoadedSubtitleRemoval]
    let confirm: (PlayerLoadedSubtitleRemoval) -> Bool
    let close: () -> Void
    @State private var review: PlayerLoadedSubtitleRemoval?
    @State private var refused = false

    var body: some View {
        List {
            Section {
                if removals.isEmpty {
                    Text("No loaded tracks for this video.").foregroundStyle(.secondary)
                }
                ForEach(removals, id: \.trackID) { removal in
                    Button {
                        refused = false
                        review = removal
                    } label: {
                        HStack(alignment: .top, spacing: VPSpace.snug) {
                            VStack(alignment: .leading, spacing: VPSpace.micro) {
                                Text(removal.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                                Text(rowDetail(removal)).font(.callout).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.forward").foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                        .frame(minHeight: VPSpace.minTapTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Reviews what would be removed from this video.")
                    .accessibilityIdentifier("player.subtitles.reviewRemoval")
                }
            } footer: {
                Text("Manage subtitles loaded for this video. Files saved in Downloads are not affected.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(.black.opacity(0.88))
        .navigationTitle("Manage Loaded Tracks")
        .navigationDestination(item: $review) { removal in
            ScrollView {
                PlayerLoadedSubtitleRemovalReview(removal: removal, isCurrent: !refused && removals.contains(removal),
                    cancel: { review = nil }, remove: {
                        if confirm(removal) { review = nil }
                        else { refused = true }
                    })
                    .padding(VPSpace.roomy)
            }
            .background(.black.opacity(0.88))
            .navigationTitle("Review Removal")
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Close", action: close).accessibilityLabel("Close subtitle menu").buttonStyle(VPBarButtonStyle(isText: true))
            }
        }
    }

    private func rowDetail(_ removal: PlayerLoadedSubtitleRemoval) -> String {
        let origin = removal.isTranslation ? "Translation" : "Loaded subtitle"
        return removal.isCurrentTrack ? "\(origin) · Selected" : origin
    }
}

struct PlayerLoadedSubtitleRemovalReview: View {
    let removal: PlayerLoadedSubtitleRemoval
    let isCurrent: Bool
    let cancel: () -> Void
    let remove: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            Text("Remove from this video?")
                .font(VPFont.title2).accessibilityAddTraits(.isHeader)
            Text(removal.title).font(VPFont.bodyEmphasis)
            if isCurrent {
                if removal.dependentTranslations == 1 {
                    Text("Also removes 1 translation made from this track.")
                } else if removal.dependentTranslations > 1 {
                    Text("Also removes \(removal.dependentTranslations) translations made from this track.")
                }
                if removal.turnsOffSubtitles {
                    Label("Subtitles will turn off.", systemImage: "captions.bubble")
                }
                Text("Saved files are not deleted.")
                    .foregroundStyle(.secondary)
            } else {
                Text("The subtitle list or selection changed. Go back and review the track again.")
                    .foregroundStyle(.secondary)
            }
            actions
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            if !typeSize.isAccessibilitySize {
                HStack(spacing: VPSpace.snug) { actionButtons }
            }
            VStack(alignment: .leading, spacing: VPSpace.snug) { actionButtons }
        }
    }

    @ViewBuilder private var actionButtons: some View {
        Button(isCurrent ? "Cancel" : "Go Back", action: cancel)
            .buttonStyle(VPButtonStyle(kind: .secondary))
        if isCurrent {
            Button("Remove Track", role: .destructive, action: remove)
                .buttonStyle(VPButtonStyle(kind: .destructive))
                .accessibilityIdentifier("player.subtitles.confirmRemoval")
        }
    }
}

struct PlayerSubtitleFileImportRequest: Equatable {
    let id = UUID()
    let trackSourceRevision: UUID
    let dataGeneration: UInt64
    let language: SubtitleFileLanguage
    var saveTarget: SavedDownloadSubtitleTarget?
    var timing: LocalSubtitleFileTiming = .fullVideo
    var episodeClock: LocalSubtitleEpisodeClock?

    static let allowedContentTypes = SubtitleFormat.localFilenameExtensions.compactMap {
        UTType(filenameExtension: $0, conformingTo: .data)
    }
}

struct SavedDownloadSubtitleTarget: Equatable, Sendable {
    let scope: SavedDownloadSubtitleScope
    let expectedID: String?
}

struct SavedDownloadSubtitleLookup: Hashable {
    let scope: SavedDownloadSubtitleScope
    let sourceRevision: UUID
    let dataGeneration: UInt64
    let refresh: UUID
}

@MainActor @Observable
final class SavedDownloadSubtitleShelf {
    enum Phase: Equatable {
        case checking
        case available(SavedDownloadSubtitle?)
        case unavailable
    }

    private var currentLookup: SavedDownloadSubtitleLookup?
    private var attempt: UUID?
    private var phase: Phase = .checking

    func phase(for lookup: SavedDownloadSubtitleLookup) -> Phase {
        currentLookup == lookup ? phase : .checking
    }

    func refresh(_ lookup: SavedDownloadSubtitleLookup,
                 read: () async throws -> SavedDownloadSubtitle?,
                 ownsLookup: () -> Bool) async {
        guard !Task.isCancelled, ownsLookup() else { return }
        let request = UUID()
        currentLookup = lookup
        attempt = request
        phase = .checking
        let result: Phase
        do { result = .available(try await read()) }
        catch { result = .unavailable }
        guard !Task.isCancelled, attempt == request, ownsLookup() else { return }
        phase = result
    }

    func retire() {
        attempt = nil
        currentLookup = nil
        phase = .checking
    }
}

struct SavedDownloadSubtitleStatusRow: View {
    let phase: SavedDownloadSubtitleShelf.Phase
    var canRetry = true
    let retry: () -> Void

    var body: some View {
        switch phase {
        case .checking:
            InlineLoadingStatusView(title: "Checking for saved subtitles…")
        case .unavailable:
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Label("Couldn’t check saved subtitles", systemImage: "exclamationmark.circle")
                    .font(.headline)
                Text("You can retry, or add a subtitle for this session.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Retry Saved Subtitles", systemImage: "arrow.clockwise", action: retry)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .disabled(!canRetry)
                    .accessibilityIdentifier("player.subtitles.retrySavedLookup")
            }
            .fixedSize(horizontal: false, vertical: true)
        case .available:
            EmptyView()
        }
    }
}

struct SavedDownloadSubtitleActions: View {
    let entry: SavedDownloadSubtitle?
    let canChoose: Bool
    let addAndSave: () -> Void
    let use: () -> Void
    let forget: () -> Void
    var episode: EpisodePlaybackCoordinate? = nil
    var remember: (() -> Void)? = nil
    var isRemembered = false

    var body: some View {
        if let episode {
            Text("Season \(episode.season), Episode \(episode.episode)")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let entry {
            Button(action: use) {
                VStack(alignment: .leading, spacing: VPSpace.micro) {
                    Label("Use Saved Subtitle", systemImage: "captions.bubble")
                    Text(entry.subtitle.fileName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if entry.timing == .episode {
                        Text("Timed from the start of this episode")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: VPSpace.minTapTarget, alignment: .leading)
            }
            .disabled(!canChoose)
            .accessibilityIdentifier("player.subtitles.useSavedFile")
            if isRemembered {
                Label("Remembered for this download", systemImage: "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let remember {
                Button(action: remember) {
                    Label("Use & Remember", systemImage: "bookmark")
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: VPSpace.minTapTarget, alignment: .leading)
                }
                .disabled(!canChoose)
                .accessibilityIdentifier("player.subtitles.rememberSavedFile")
                .accessibilityHint("Restores this subtitle when you reopen this exact download.")
            }
        }
        Button(action: addAndSave) {
            Label(addTitle, systemImage: "tray.and.arrow.down")
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: VPSpace.minTapTarget, alignment: .leading)
        }
        .disabled(!canChoose)
        .accessibilityIdentifier("player.subtitles.saveFile")
        if entry != nil {
            Button(role: .destructive, action: forget) {
                Label("Forget Saved Subtitle", systemImage: "trash")
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: VPSpace.minTapTarget, alignment: .leading)
            }
            .foregroundStyle(canChoose ? Color.red : Color.secondary)
            .disabled(!canChoose)
            .accessibilityIdentifier("player.subtitles.forgetSavedFile")
        }
        Text(savedFileNote)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var savedFileNote: LocalizedStringKey {
        if isRemembered { return "Reopens with this subtitle. Choose Off or another saved track to change your preference." }
        if entry != nil && remember != nil { return "Use Saved Subtitle applies once. Use & Remember applies when this download reopens." }
        return episode == nil ? "The saved copy stays on this device with this download."
            : "Saved only for this episode on this download."
    }

    private var addTitle: LocalizedStringKey {
        if entry != nil { return "Replace Saved Subtitle" }
        return episode == nil ? "Add and Save for This Download" : "Add and Save for This Episode"
    }
}

struct PlayerSubtitleFileTimingOptions: View {
    let clock: LocalSubtitleEpisodeClock
    let selection: LocalSubtitleFileTiming
    let canChoose: Bool
    let select: (LocalSubtitleFileTiming) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text("Subtitle File Timing").font(.headline).accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.tight) {
                    option("Full Video", timing: .fullVideo).fixedSize(horizontal: true, vertical: false)
                    option("This Episode", timing: .episode).fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    option("Full Video", timing: .fullVideo)
                    option("This Episode", timing: .episode)
                }
            }
            Text("Use This Episode for a subtitle that starts at the beginning of the episode. The episode starts at \(clock.interval.lowerBound.formattedDuration) in this video.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func option(_ title: LocalizedStringKey, timing: LocalSubtitleFileTiming) -> some View {
        Button { select(timing) } label: {
            Label(title, systemImage: timing == selection ? "checkmark.circle.fill" : "circle")
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(VPButtonStyle(kind: timing == selection ? .selected : .secondary))
        .disabled(!canChoose)
        .accessibilityAddTraits(timing == selection ? [.isSelected] : [])
        .accessibilityIdentifier("player.subtitles.fileTiming.\(timing.rawValue)")
    }
}

struct PlayerSubtitleFileImportSection: View {
    let canChoose: Bool
    let message: String?
    let language: SubtitleFileLanguage
    let selectLanguage: (SubtitleFileLanguage) -> Void
    let choose: () -> Void
    let cancelReading: (() -> Void)?
    let savedActions: SavedDownloadSubtitleActions?
    var savedStatus: SavedDownloadSubtitleStatusRow? = nil
    var timingOptions: PlayerSubtitleFileTimingOptions? = nil

    var body: some View {
        Section("On This Device") {
            if let timingOptions { timingOptions }
            Button(action: choose) {
                Label("Add Subtitle File", systemImage: "doc.badge.plus")
                    .frame(minHeight: VPSpace.minTapTarget, alignment: .leading)
            }
            .disabled(!canChoose)
            .accessibilityIdentifier("player.subtitles.importFile")
            .accessibilityHint("Choose a text subtitle file to use in this player window.")
            Menu {
                Picker("File language", selection: Binding(get: { language }, set: selectLanguage)) {
                    ForEach(Self.languages, id: \.self) { choice in
                        Text(Self.label(choice)).tag(choice)
                    }
                }
            } label: {
                Label(Self.label(language), systemImage: "globe")
                    .frame(minHeight: VPSpace.minTapTarget, alignment: .leading)
            }
            .disabled(!canChoose)
            .accessibilityLabel("File language")
            .accessibilityValue(Self.label(language))
            .accessibilityHint("Applies to the next subtitle file you add.")
            .accessibilityIdentifier("player.subtitles.importLanguage")
            if let cancelReading {
                SubtitleCatalogPendingRow(operation: .fileImport, cancel: cancelReading)
            } else if let message {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(VPColor.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("SRT, WebVTT, ASS, SSA and TTML/DFXP text captions. TTML uses the player’s styling. Add Subtitle File is for this session only.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let savedActions {
                savedActions
            } else if let savedStatus {
                savedStatus
            }
            Text("If older subtitles look garbled, pick the file’s language before adding it again.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private static let languages: [SubtitleFileLanguage] = [.automatic, .unspecified]
        + ["ar", "zh-Hans", "zh-Hant", "nl", "en", "fr", "de", "el", "he", "hi", "id", "it", "ja", "ko", "pl", "pt", "ru",
           "es", "sv", "th", "tr", "uk", "vi"].sorted { label(.language($0)).localizedCompare(label(.language($1))) == .orderedAscending }
            .map(SubtitleFileLanguage.language)

    private static func label(_ language: SubtitleFileLanguage) -> String {
        switch language {
        case .automatic: "Detect from Filename"
        case .unspecified: "Not Specified"
        case .language("zh-Hans"): Locale.current.localizedString(forIdentifier: "zh_Hans") ?? "Chinese (Simplified)"
        case .language("zh-Hant"): Locale.current.localizedString(forIdentifier: "zh_Hant") ?? "Chinese (Traditional)"
        case .language(let code): Locale.current.localizedString(forLanguageCode: code) ?? code
        }
    }
}
