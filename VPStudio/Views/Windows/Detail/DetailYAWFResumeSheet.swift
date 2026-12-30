import SwiftUI

@MainActor
@Observable
final class DetailYAWFResumeWorkspace {
    enum Phase: Equatable {
        case loading, result(YAWFDetailResumeRead), failed(String)
        case checkingNext, next(YAWFDetailNextRead, from: YAWFExactSearchResume), openingNext(YAWFDetailNextOffer)
    }

    func findNext(after completion: YAWFExactSearchResume, ownsRequest: () -> Bool,
                  read: () async throws -> YAWFDetailNextRead) async {
        guard !Task.isCancelled, ownsRequest() else { return }
        switch phase {
        case .result(.watchedEpisode(let owner)), .next(_, from: let owner):
            guard owner == completion else { return }
        default: return
        }
        let id = UUID()
        operation = id
        phase = .checkingNext
        do {
            let next = try await read()
            guard !Task.isCancelled, ownsRequest(), operation == id else { return }
            if case .resume(let selection) = next { phase = .result(.saved(selection)) }
            else { phase = .next(next, from: completion) }
        } catch {
            guard !Task.isCancelled, ownsRequest(), operation == id else { return }
            phase = .failed(Self.message(for: error))
        }
    }

    func open(_ choice: TorrentResult, from offer: YAWFDetailNextOffer, ownsRequest: () -> Bool,
              resolve: () async throws -> PlayerSessionRequest) async -> PlayerSessionRequest? {
        guard !Task.isCancelled, ownsRequest(), case .next(.sources(let live), from: _) = phase,
              live == offer, offer.choices.contains(choice)
        else { return nil }
        let id = UUID()
        operation = id
        phase = .openingNext(offer)
        do {
            let request = try await resolve()
            guard !Task.isCancelled, ownsRequest(), operation == id else { return nil }
            return request
        } catch {
            guard !Task.isCancelled, ownsRequest(), operation == id else { return nil }
            phase = .failed(Self.message(for: error))
            return nil
        }
    }

    private static func message(for error: Error) -> String {
        (error as? YAWFCatalogError)?.localizedDescription
            ?? (error as? YAWFHistoryResumeError)?.localizedDescription
            ?? (error as? PlayerEpisodeContinuationError)?.localizedDescription
            ?? (error as? SourceFilterError)?.localizedDescription
            ?? "Couldn’t open the next episode from YAWF. Your saved positions haven’t been changed."
    }

    private(set) var phase: Phase = .loading
    @ObservationIgnored private var operation = UUID()

    func load(ownsRequest: () -> Bool, read: () async throws -> YAWFDetailResumeRead) async {
        guard !Task.isCancelled, ownsRequest() else { return }
        let id = UUID()
        operation = id
        phase = .loading
        do {
            let value = try await read()
            guard !Task.isCancelled, operation == id, ownsRequest() else { return }
            phase = .result(value)
        } catch {
            guard !Task.isCancelled, operation == id, ownsRequest() else { return }
            phase = .failed((error as? YAWFCatalogError)?.localizedDescription
                ?? "Couldn’t verify a saved position for this title. Try again.")
        }
    }

    func retire() {
        operation = UUID()
        phase = .loading
    }
}

struct DetailYAWFResumeSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    private var presentPlayerWindow = PlayerWindowPresentation()
    let title: MediaPreview
    let ownsSelection: () -> Bool
    @State private var workspace = DetailYAWFResumeWorkspace()
    @State private var readID = UUID()
    @State private var nextRequest: NextRequest?

    private struct NextRequest: Identifiable {
        enum Action {
            case find(YAWFExactSearchResume)
            case play(TorrentResult, YAWFDetailNextOffer)
        }
        let id = UUID()
        let action: Action
    }

    var body: some View {
        NavigationStack {
            if case .result(.saved(let selection)) = workspace.phase {
                YAWFViewingHistoryView(searchResume: selection, ownsSearchResume: {
                    canRead && workspace.phase == .result(.saved(selection))
                }, refreshSearchResume: {
                    if canRead { restart() }
                }, resumeBackTitle: "Back to Details")
            } else {
                VPPageShell(title: "Resume from YAWF", subtitle: title.title, suppressesBackgroundMaterial: true) {
                    detailHistoryContent
                }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        VPDismissButton("Done") { dismiss in retire(); dismiss() }.buttonStyle(VPBarButtonStyle(isText: true))
                    }
                }
            }
        }
        .task(id: readID) {
            await workspace.load(ownsRequest: { canRead }) {
                try await appState.yawfStreamClient.serverTitleResume(title)
            }
        }
        .task(id: nextRequest?.id) {
            if let nextRequest { await perform(nextRequest) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { retire(); dismiss() }
        }
        .onDisappear { retire() }
    }

    @ViewBuilder private var detailHistoryContent: some View {
        switch workspace.phase {
        case .loading:
            ProgressView("Checking this title’s saved position…")
        case .checkingNext:
            ProgressView("Checking the next episode…")
        case .next(let result, from: let completion):
            DetailYAWFNextEpisodePanel(read: result, opening: false, retry: {
                findNext(after: completion)
            }, choose: chooseReadySource)
        case .openingNext(let offer):
            DetailYAWFNextEpisodePanel(read: .sources(offer), opening: true, retry: restart, choose: chooseReadySource)
        default:
            DetailYAWFResumeNotice(phase: workspace.phase, retry: restart, findNext: findNext)
        }
    }

    private func findNext(after completion: YAWFExactSearchResume) {
        if nextRequest == nil, canRead { nextRequest = .init(action: .find(completion)) }
    }

    private func chooseReadySource(_ source: TorrentResult, from offer: YAWFDetailNextOffer) {
        guard nextRequest == nil, canRead else { return }
        nextRequest = .init(action: .play(source, offer))
    }

    private func perform(_ request: NextRequest) async {
        func ownsRequest() -> Bool { canRead && nextRequest?.id == request.id }
        defer { if nextRequest?.id == request.id { nextRequest = nil } }
        switch request.action {
        case .find(let selection):
            await workspace.findNext(after: selection, ownsRequest: ownsRequest) {
                try await appState.yawfStreamClient.serverTitleNext(after: selection)
            }
        case .play(let source, let offer):
            let player = await workspace.open(source, from: offer, ownsRequest: ownsRequest) {
                let player = try await appState.yawfStreamClient.resolveServerTitleNext(source, offer: offer)
                guard player.playbackScope.admits(player.stream), PlayerStreamURLPolicy.isLaunchable(player.stream) else {
                    throw YAWFHistoryResumeError.sourceUnavailable
                }
                #if os(visionOS)
                let mode = PlayerPlaybackMode.resolved(try await appState.settingsManager.getString(key: SettingsKeys.playerPlaybackMode))
                guard PlayerEngineSelector().canOpenInWindow(player.stream, playbackMode: mode) else {
                    throw PlayerEpisodeContinuationError.noReadySourceForPlaybackMode(mode)
                }
                #endif
                return player
            }
            guard !Task.isCancelled, ownsRequest(), let player else { return }
            dismiss()
            appState.beginEmbeddedPlayerSession(player)
            presentPlayerWindow(player)
        }
    }

    private var canRead: Bool {
        ownsSelection() && scenePhase != .background && appState.activePlayerSession == nil
            && !appState.isResettingAllData && !appState.isSwitchingYAWFViewingProfile
    }

    private func restart() {
        retire()
        readID = UUID()
    }

    private func retire() {
        nextRequest = nil
        workspace.retire()
    }
}

struct DetailYAWFResumeNotice: View {
    let phase: DetailYAWFResumeWorkspace.Phase
    let retry: () -> Void
    var findNext: (YAWFExactSearchResume) -> Void = { _ in }

    var body: some View {
        switch phase {
        case .result(.hidden):
            VPStateCard(systemImage: "eye.slash", title: "Resume is hidden in Guest Mode",
                        message: "Server positions are not shown while Guest Mode is on.")
        case .result(.restricted):
            VPStateCard(systemImage: "person.crop.circle.badge.exclamationmark", title: "Resume unavailable",
                        message: "This viewing profile doesn’t allow saved positions here.")
        case .result(.none):
            VPStateCard(systemImage: "clock", title: "No saved position on YAWF",
                        message: "On-device watch progress is separate and is still available from Details.")
        case .result(.watchedMovie):
            VPStateCard(systemImage: "checkmark.circle", title: "Movie watched",
                        message: "There’s no unfinished position to resume.")
        case .result(.watchedEpisode(let completion)):
            let episode = completion.entry.coordinate
            let canFindNext = (episode?.season ?? 0) > 0 && completion.detailCatalog?.imdbID != nil
            VPStateCard(systemImage: "checkmark.circle",
                        title: episode.map { "Watched · S\($0.season)E\($0.episode)" } ?? "Episode watched",
                        message: canFindNext ? "Check for ready sources for the next episode."
                            : "Choose an episode from Details.",
                        actionTitle: canFindNext ? "Find Next" : nil,
                        action: canFindNext ? { findNext(completion) } : nil)
        case .failed(let message):
            VPStateCard(systemImage: "clock.badge.exclamationmark", title: "Couldn’t check YAWF",
                        message: message, actionTitle: "Try Again", action: retry)
        case .loading, .result(.saved), .checkingNext, .next, .openingNext:
            EmptyView()
        }
    }
}

struct DetailYAWFNextEpisodePanel: View {
    let read: YAWFDetailNextRead
    let opening: Bool
    let retry: () -> Void
    let choose: (TorrentResult, YAWFDetailNextOffer) -> Void

    var body: some View {
        switch read {
        case .noReleasedSuccessor:
            VPStateCard(systemImage: "calendar", title: "No released next episode found",
                        message: "The server hasn’t confirmed the next episode in this series.",
                        actionTitle: "Check Again", action: retry)
        case .alreadyWatched(let episode):
            VPStateCard(systemImage: "checkmark.circle", title: "S\(episode.seasonNumber)E\(episode.episodeNumber) already watched",
                        message: "Choose an episode from Details.")
        case .unverifiedPosition(let episode):
            VPStateCard(systemImage: "clock.badge.exclamationmark", title: "Couldn’t verify the next position",
                        message: "YAWF has conflicting history for S\(episode.seasonNumber)E\(episode.episodeNumber).",
                        actionTitle: "Check Again", action: retry)
        case .sources(let offer):
            let episode = offer.episode
            VPPageHeading(title: "Next · S\(episode.seasonNumber)E\(episode.episodeNumber)", subtitle: episode.title)
            if !offer.choices.isEmpty {
                Text("Starts from the beginning.")
                    .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
            }
            if opening { ProgressView("Checking the selected source…") }
            YAWFReadyVersionsView(versions: offer.versions, action: .play, isOpening: opening, retry: retry,
                choose: { choose($0, offer) })
        case .resume:
            // Opens the shared Ready Sources view instead of a blank state.
            EmptyView()
        }
    }
}
