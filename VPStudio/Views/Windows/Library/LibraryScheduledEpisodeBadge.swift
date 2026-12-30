import SwiftUI

struct LibraryScheduledEpisodeBadge: View {
    let schedule: LibraryScheduledEpisode

    var body: some View {
        let date = schedule.shortDate
        ViewThatFits(in: .horizontal) {
            Label("Scheduled · \(date)", systemImage: "calendar")
            Label(date, systemImage: "calendar")
            Text(date)
        }
        .lineLimit(1)
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(.black.opacity(0.84), in: VPPillShape())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenSchedule)
        .allowsHitTesting(false)
    }

    private var spokenSchedule: String {
        let date = schedule.spokenDate
        if let episode = schedule.release.episode {
            return "Season \(episode.seasonNumber), episode \(episode.episodeNumber), scheduled \(date)"
        }
        return "Scheduled \(date)"
    }
}
