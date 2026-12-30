#if os(visionOS)
import SwiftUI

/// The room and the player are separate scenes. A tap only carries an opaque
/// ticket, never the episode, download, or authority to start a new source.
struct ImmersiveEpisodeLinks {
    typealias Candidate = PlayerSessionRequest.NextEpisodeCandidate
    enum Action: Sendable { case guide, next }
    struct Request: Sendable {
        let id: UUID
        let action: Action
    }

    struct Context: Equatable {
        let guide: PlayerNowPlayingEpisodeGuideOffer
        let timeline: UUID
        let room: UInt64
        let expansion: UUID?
        let guest: Bool
        let series: String
        let episode: String?
        let coordinate: EpisodePlaybackCoordinate?
        let next: Candidate?

        init?(guide: PlayerNowPlayingEpisodeGuideOffer?, timeline: UUID, room: UInt64, expansion: UUID?,
              guest: Bool, series: String, episode: String?, coordinate: EpisodePlaybackCoordinate?, next: Candidate?) {
            guard let guide, case .device = guide.destination, guide.scope.tracksLocalViewing,
                  !guide.episodeID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            self.guide = guide
            self.timeline = timeline
            self.room = room
            self.expansion = expansion
            self.guest = guest
            self.series = series
            self.episode = PlayerEpisodeDisplayPolicy.normalized(episode)
            self.coordinate = coordinate
            self.next = next.flatMap { candidate in
                guard guide.scope.admits(candidate), candidate.episodeId != guide.episodeID,
                      !candidate.episodeId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let destination = EpisodePlaybackCoordinate(season: candidate.seasonNumber, episode: candidate.episodeNumber),
                      destination != coordinate else { return nil }
                if let tagged = EpisodePlaybackCoordinate(episodeID: candidate.episodeId), tagged != destination { return nil }
                return candidate
            }
        }

        var number: String? { coordinate.map { "S\($0.season) E\($0.episode)" } }

        var episodeName: String? {
            guard let episode, episode != series else { return nil }
            guard let coordinate,
                  let tag = PlayerEpisodeDisplayPolicy.label(season: coordinate.season, episode: coordinate.episode)
            else { return episode }
            if episode == tag { return nil }
            let prefix = tag + " - "
            return episode.hasPrefix(prefix) ? String(episode.dropFirst(prefix.count)) : episode
        }
    }

    private let id = UUID()
    let context: Context

    func request(_ action: Action) -> Request { Request(id: id, action: action) }

    func acceptedAction(_ request: Request, current: Context?) -> Action? {
        guard request.id == id, context == current, request.action != .next || context.next != nil else { return nil }
        return request.action
    }
}

/// Keep the episode number in front of the truncating series title. Both
/// shortcuts use the existing header, never the seek bar or chapter buttons.
struct ImmersiveEpisodeHeader: View {
    let links: ImmersiveEpisodeLinks
    let chapter: String?
    let showsLabels: Bool
    let send: (ImmersiveEpisodeLinks.Request) -> Void

    private var item: ImmersiveEpisodeLinks.Context { links.context }

    var body: some View {
        HStack(spacing: VPSpace.tight) {
            Button { send(links.request(.guide)) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "rectangle.stack")
                        .font(.title3.weight(.medium))
                        .frame(width: 40, height: 40)
                        .background(.white.opacity(0.12), in: VPPillShape())
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            if let number = item.number {
                                Text(verbatim: number).monospacedDigit().layoutPriority(1)
                            }
                            Text(item.series)
                                .foregroundStyle(.white.opacity(item.number == nil ? 1 : 0.78))
                        }
                        .font(.headline).minimumScaleFactor(0.78)
                        Text(chapter ?? item.episodeName ?? "Episodes")
                            .font(.subheadline).foregroundStyle(.white.opacity(0.76))
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .foregroundStyle(.white)
                .frame(minHeight: ImmersiveControlsPolicy.controlButtonDiameter)
                .contentShape(VPPillShape())
            }
            .hoverEffect(.highlight)
            .accessibilityLabel("Browse Episodes")
            .accessibilityValue([item.series, item.number, item.episodeName, chapter].compactMap { $0 }.joined(separator: ", "))
            .accessibilityHint("Choose a season or episode without leaving the room")
            .accessibilityIdentifier("player.room.episodes")

            if let next = item.next {
                nextButton(PlayerToolsNextEpisodePresentation(next))
            }
        }
    }

    private func nextButton(_ offer: PlayerToolsNextEpisodePresentation) -> some View {
        Button { send(links.request(.next)) } label: {
            ViewThatFits {
                if showsLabels {
                    VStack(spacing: 2) {
                        Text(LocalizedStringKey(offer.dockAction ?? "Next"))
                            .font(.callout.weight(.semibold))
                        Text(verbatim: offer.dockCoordinate)
                            .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.8))
                    }.fixedSize()
                }
                Image(systemName: Self.nextSymbol(offer)).font(.title3.weight(.medium))
            }
            .frame(width: showsLabels ? 82 : 60, height: 60)
            .foregroundStyle(.white)
            .background(.white.opacity(0.14), in: VPPillShape())
            .contentShape(VPPillShape())
        }
        .hoverEffect(.highlight)
        .accessibilityLabel(offer.title)
        .accessibilityValue(offer.detail)
        .help("\(offer.title) · \(offer.detail)")
        .accessibilityIdentifier("player.room.nextEpisode")
    }

    static func nextSymbol(_ offer: PlayerToolsNextEpisodePresentation) -> String {
        // forward.end.fill belongs to Next Chapter, directly below.
        if offer.resumes { return "play.circle" }
        return offer.dockAction == nil ? "play.rectangle.fill" : offer.symbol
    }
}
#endif
