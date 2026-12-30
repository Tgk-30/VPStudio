import SwiftUI

/// Content first. Decoder/source details stay collapsed until requested.
struct PlayerMediaInformationView: View {
    let information: PlayerMediaInformation
    var isRoom = false
    /// Drawn in the player window's panel layer: whole blocks in a stack, each marked as a row,
    /// so the panel ends below a block, never through it (owner item 4: the synopsis ran 38 pt
    /// past the surface on 75).
    @Environment(\.isPlayerDockPanel) private var inWindowPanel

    var body: some View {
        if isRoom {
            // The room's page scrolls as a whole (RoomPanelPage).
            roomContent.disclosureGroupStyle(PlayerDetailsDisclosureStyle())
        } else if inWindowPanel {
            summary.frame(maxWidth: .infinity, alignment: .leading).playerToolsRowSpan()
            if information.notice != nil { notice.frame(maxWidth: .infinity, alignment: .leading).playerToolsRowSpan() }
            if hasPlaybackDetails { playbackDetails.disclosureGroupStyle(PlayerDetailsDisclosureStyle()).playerToolsRowSpan() }
            if let overview = information.episode?.overview {
                story("This Episode", overview: overview).frame(maxWidth: .infinity, alignment: .leading).playerToolsRowSpan()
            }
            if let overview = information.details?.overview {
                story(information.titleStoryHeading, overview: overview)
                    .frame(maxWidth: .infinity, alignment: .leading).playerToolsRowSpan()
            }
        } else {
            Section { summary }
            if information.notice != nil { Section { notice } }
            if hasPlaybackDetails { Section { playbackDetails } }
            if let overview = information.episode?.overview {
                Section("This Episode") { Text(overview).textSelection(.enabled) }
            }
            if let overview = information.details?.overview {
                Section(information.titleStoryHeading) { Text(overview).textSelection(.enabled) }
            }
        }
    }

    var roomContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            summary
            notice
            playbackDetails
            if let overview = information.episode?.overview { story("This Episode", overview: overview) }
            if let overview = information.details?.overview { story(information.titleStoryHeading, overview: overview) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, 10)
    }

    private var summary: some View {
        PlayerMediaInformationHeader(information: information, isRoom: isRoom)
    }

    @ViewBuilder private var notice: some View {
        switch information.notice {
        case .downloadsOnly:
            PlayerDownloadsOnlyNotice()
        case .serverHistory(let message):
            Label(message, systemImage: "clock").font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
        case .cloudFile:
            Label("Cloud file · Does not save to viewing history", systemImage: "cloud")
                .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
        case nil:
            EmptyView()
        }
    }

    private func story(_ heading: String, overview: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(heading).font(.headline).accessibilityAddTraits(.isHeader)
            Text(overview).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var hasPlaybackDetails: Bool {
        information.playback != nil || information.player != nil || information.quality != nil || !information.warnings.isEmpty
    }

    @ViewBuilder private var playbackDetails: some View {
        if hasPlaybackDetails {
            let details = information.playback
            DisclosureGroup {
                if let explanation = details?.explanation {
                    Text(explanation).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let quality = information.quality { detail("Source", quality) }
                if !isRoom, let window = details?.window { detail("Window", window) }
                if let size = details?.fileSize { detail("File size", size) }
                if let file = details?.file { detail("File", file) }
                if let version = details?.version { detail("VPStudio", version) }
                ForEach(information.warnings, id: \.self) { warning in
                    Text(warning).font(.caption).foregroundStyle(.secondary)
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Playback Details").font(.headline)
                    if let summary = details?.summary ?? information.player {
                        Text(summary).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func detail(_ label: LocalizedStringKey, _ value: String) -> some View {
        let title = Text(label).foregroundStyle(.secondary)
        let reading = Text(verbatim: value)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                title.fixedSize()
                Spacer(minLength: 0)
                reading.fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                title
                reading.fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

/// The system insets a disclosure's label by 16 pt for a plate it draws only when looked at, so
/// "Playback Details" stood out of line with the headings above and below it.
struct PlayerDetailsDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { configuration.isExpanded.toggle() } label: {
                HStack(spacing: 12) {
                    configuration.label
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
                .contentShape(Rectangle())
                #if os(visionOS)
                .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous).inset(by: -8))
                #endif
            }
            .buttonStyle(.plain)
            #if os(visionOS)
            .hoverEffect(.highlight)
            #endif
            .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")
            if configuration.isExpanded { configuration.content }
        }
    }
}

private struct PlayerMediaInformationHeader: View {
    let information: PlayerMediaInformation
    let isRoom: Bool

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                identity
            } else if let still = information.episodeStillURL, still != information.posterURL {
                SecureAsyncArtworkImage(url: still, maximumPixelSize: MediaCardPresentation.continueWatching.maximumPixelSize,
                    cachedAlternateSizes: ArtworkDecodeReuse.landscapeAlternates,
                    readsSavedPublicArtworkOnly: usesSavedArtworkOnly) { phase, pixels in
                    if let image = phase.image {
                        let width: CGFloat = isRoom ? 184 : 216
                        header(artworkWidth: width) {
                            Color.clear.overlay {
                                if LandscapeArtworkComposition.layout(for: pixels) == .cover {
                                    image.resizable().scaledToFill()
                                } else {
                                    image.resizable().scaledToFit()
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                        .background(VPColor.abyss)
                                }
                            }
                            .frame(width: width, height: width * 9 / 16)
                        }
                    } else {
                        posterSummary(requestsEnabled: phase.error != nil)
                    }
                }
            } else {
                posterSummary()
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var usesSavedArtworkOnly: Bool { information.notice == .downloadsOnly }

    @ViewBuilder private func posterSummary(requestsEnabled: Bool = true) -> some View {
        if let posterURL = information.posterURL {
            SecureAsyncArtworkImage(url: posterURL, maximumPixelSize: 256,
                cachedAlternateSizes: ArtworkDecodeReuse.fittedPortraitAlternates, requestsEnabled: requestsEnabled,
                readsSavedPublicArtworkOnly: usesSavedArtworkOnly) { phase in
                switch phase {
                case .empty:
                    if requestsEnabled {
                        header(artworkWidth: 76) {
                            ProgressView().controlSize(.small)
                                .frame(width: 76, height: 114)
                                .background(.quaternary.opacity(0.2))
                        }
                    } else {
                        identity
                    }
                case .success(let image):
                    header(artworkWidth: 76) {
                        image.resizable().scaledToFit().frame(width: 76, height: 114)
                    }
                case .failure:
                    identity
                @unknown default:
                    identity
                }
            }
        } else {
            identity
        }
    }

    private var identity: some View {
        let facts = PlayerWindowRuntime.facts(details: information.details, episode: information.episode,
            minutes: isRoom ? nil : information.playback?.runtimeMinutes, dock: false)
        return VStack(alignment: .leading, spacing: VPSpace.tight) {
            if let episodeTitle = information.episodeTitle {
                Text(information.title).font(VPFont.label).foregroundStyle(.secondary)
                Text(episodeTitle).font(VPFont.title2)
            } else {
                Text(information.title).font(VPFont.title2)
            }
            if !facts.isEmpty {
                Text(facts.joined(separator: " · ")).font(VPFont.label).foregroundStyle(.secondary)
            }
            if let details = information.details, !details.genres.isEmpty {
                Text(details.genres.joined(separator: " · ")).font(VPFont.caption).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func header<Artwork: View>(artworkWidth: CGFloat, @ViewBuilder artwork: () -> Artwork) -> some View {
        let plate = artwork().frame(width: artworkWidth)
            .clipShape(RoundedRectangle(cornerRadius: VPRadius.control))
            .accessibilityHidden(true)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: VPSpace.normal) {
                identity.frame(minWidth: 168, idealWidth: 218, maxWidth: .infinity, alignment: .leading)
                plate
            }
            VStack(alignment: .leading, spacing: VPSpace.snug) {
                identity
                plate
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
