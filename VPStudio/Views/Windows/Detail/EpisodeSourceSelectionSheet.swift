import SwiftUI

struct EpisodeSourceSelectionSheet: View {
    let selection: PlayerEpisodeSourceSelection
    let appState: AppState
    @State private var relatedTitle: MediaPreview?

    var body: some View {
        NavigationStack {
            DetailView(
                preview: selection.preview,
                initialAction: .chooseSources,
                sourceRecovery: selection.purpose == .replaceCurrentSource ? selection : nil,
                onSelectRelatedTitle: { relatedTitle = $0 },
                initialViewModel: fixtureViewModel
            )
            .navigationDestination(item: $relatedTitle) { preview in
                DetailView(preview: preview, onSelectRelatedTitle: { relatedTitle = $0 },
                           initialViewModel: fixtureViewModel)
            }
        }
        .environment(appState)
        .frame(minWidth: selection.purpose == .replaceCurrentSource ? 500 : 900,
               idealWidth: selection.purpose == .replaceCurrentSource ? 680 : nil,
               minHeight: selection.purpose == .replaceCurrentSource ? 440 : 600)
    }

    private var fixtureViewModel: DetailViewModel? {
        #if DEBUG && targetEnvironment(simulator)
        return FunctionalSimulatorQA.episodeSourceSelectionModel(appState: appState)
        #else
        return nil
        #endif
    }
}

struct CurrentSourceRecoveryHeading: View {
    let title: String
    let episode: String?
    let hasVisibleSources: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            VPPageHeading(title: "Choose Another Source", subtitle: [title, episode].compactMap { $0 }.joined(separator: " · "))
            if hasVisibleSources {
                Text("Choose a stream below. If you have a saved position, playback will continue from it.")
                    .font(.subheadline)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
