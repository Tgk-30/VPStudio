import SwiftUI

/// Where the viewer stands in this title on the YAWF server, for the words on the title page's YAWF Stream button and
/// for nothing else: a press reads the place again. No answer, a late one or a refusal leaves the button as it was.
@MainActor
@Observable
final class DetailServerPlace {
    /// Whose place is asked for. An answer counts only for the question it was given to.
    struct Question: Equatable {
        let titleID: String
        /// New with every change of server, viewer or connection.
        let settingsID: UUID
        /// New with every visit: after a film closes, and when Guest Mode goes on or off.
        let visit: UUID
    }

    enum Place: Equatable {
        case film, episode(EpisodePlaybackCoordinate)

        init?(_ saved: YAWFExactSearchResume) {
            switch saved.entry.type {
            case .movie: self = .film
            case .series:
                guard let coordinate = saved.entry.coordinate else { return nil }
                self = .episode(coordinate)
            case nil: return nil
            }
        }

        func words(_ language: NavigationLanguage) -> String {
            let resume = PlayerDockText.text("Resume on YAWF", language)
            guard case .episode(let place) = self else { return resume }
            return resume + " · " + SeriesDetailPresentationPolicy.episodeContextText(season: place.season, episodeNumber: place.episode)
        }
    }

    static let limit = Duration.seconds(8)
    /// The page draws its own content first.
    static let settling = Duration.seconds(1)

    private var answer: (question: Question, place: Place)?
    @ObservationIgnored private var asked: Question?

    func place(for question: Question?) -> Place? {
        guard let question, let answer, answer.question == question else { return nil }
        return answer.place
    }

    /// Answered or refused once for each question, however often the page is drawn or comes back. Leaving, Play or a new
    /// question cancels it; one that was cut short is asked again if the page returns to it.
    func ask(_ question: Question?, settling: Duration = DetailServerPlace.settling, limit: Duration = DetailServerPlace.limit,
             read: @escaping @Sendable () async throws -> YAWFDetailResumeRead?) async {
        guard let question, asked != question else { return }
        try? await Task.sleep(for: settling)
        guard !Task.isCancelled else { return }
        asked = question
        let clock = ContinuousClock(), end = clock.now + limit
        let reading = Task { try await read() }
        let stop = Task {
            try? await Task.sleep(for: limit)
            reading.cancel()
        }
        let reply = await withTaskCancellationHandler { try? await reading.value } onCancel: { reading.cancel() }
        stop.cancel()
        if Task.isCancelled, asked == question { asked = nil }
        // Also for a read that goes on after it was cancelled.
        guard !Task.isCancelled, clock.now < end, asked == question,
              case .saved(let saved)? = reply, let place = Place(saved) else { return }
        answer = (question, place)
    }

    /// `access` is `YAWFStreamClient.sessionInUse()`. Without one nothing is sent: nobody is signed in for the sake of a label.
    /// The read is tied to it, so it is refused if the connection, server or profile changes in between.
    nonisolated static func read(_ title: MediaPreview, over access: YAWFCatalogAccess?) async throws -> YAWFDetailResumeRead? {
        guard let access else { return nil }
        try Task.checkCancellation()
        return try await access.client.serverTitleResume(title, catalogAccess: access)
    }
}

/// The YAWF Stream button once it can name the place: the person as before, with the words beside it on the same drawn face.
struct DetailServerPlaceLabel: View {
    let words: String
    var onArtwork = false
    var corners = VPAppearanceStore.shared.preferences.corners

    var body: some View {
        HStack(spacing: VPSpace.tight) {
            Image(systemName: "person.crop.circle")
            Text(words).font(.callout.weight(.medium)).monospacedDigit()
        }
        .modifier(VPBarButtonFace(onArtwork: onArtwork, isText: true, corners: corners, side: .trailing))
    }
}
