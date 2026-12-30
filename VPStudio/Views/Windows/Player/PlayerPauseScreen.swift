import SwiftUI

/// When the movie window shows the paused title card. Modeled on YAWF
/// Stream's paused player: it stays out of the way of seeking, buffering,
/// failures and rooms, and any work with the controls puts it away.
enum PlayerPauseScreenPolicy {
    /// The scrim under the text block, from the leading edge: how dark it starts and where
    /// along the width it ends. The picture's own dim runs top to bottom and is weakest
    /// where the synopsis sits, so over a bright frame the text needs this second, local
    /// backing. It ends before the trailing third, which stays as open as before.
    static func textScrimStops(increasedContrast: Bool) -> [(opacity: Double, location: Double)] {
        let start = increasedContrast ? 0.76 : 0.56
        return [(start, 0), (start * 0.82, 0.5), (0, 0.78)]
    }
    /// With Reduce Transparency the picture is not read through at all behind the text:
    /// one even, near-opaque dim.
    static let reducedTransparencyDim: Double = 0.86

    struct State: Equatable {
        var hasPlayedOnce = true
        /// The engine is ready, stopped, and the viewer asked for a pause.
        var isPausedByViewer = true
        var hasPendingPlay = false
        /// The viewer moves the timeline, or a skip failed and offers its retry.
        var isSeeking = false
        /// A skip in the paused film: its picture is on its way.
        var isAwaitingPicture = false
        var isBuffering = false
        var hasFailed = false
        var hasEnded = false
        /// An immersive room, Apple's expanded player, or Cinema owns the picture.
        var isInRoom = false
        /// A resume prompt, finished-watching card or Up Next prompt is up.
        var hasOtherPrompt = false
        var isControlsLocked = false
    }

    /// A quick pause and play should not flash a card over the picture.
    static let revealDelay: Duration = .milliseconds(900)

    /// Like YAWF Stream's, the card shows on every pause by the viewer. A
    /// caption on screen no longer keeps it away: it stays drawn above the
    /// dim and the card fits around it (`PlayerPauseScreen.captionFrames`).
    static func shows(_ state: State) -> Bool {
        state.hasPlayedOnce && state.isPausedByViewer && !state.hasPendingPlay && !state.isSeeking
            && !state.isAwaitingPicture && !state.isBuffering
            && !state.hasFailed && !state.hasEnded && !state.isInRoom && !state.hasOtherPrompt
            && !state.isControlsLocked
    }

    /// A card that is up stays while a skip in the paused film waits for its picture: taken away at each press and put
    /// back a second later, several skips made the picture go bright and dark. One that is not up waits (`shows`).
    static func stays(_ state: State) -> Bool {
        var landed = state
        landed.isAwaitingPicture = false
        landed.isBuffering = false
        return shows(landed)
    }

    /// Room between the card's text and a caption it must not cover.
    static let captionGap: CGFloat = 8
    /// The card's own padding inside its top and bottom insets.
    static let cardTopPadding: CGFloat = 24
    static let cardBottomPadding: CGFloat = 20

    /// The card's top and bottom insets that keep its text clear of the
    /// captions on screen (frames in the card's own coordinates). A caption in
    /// the upper half pushes the card's top down; any other pushes its bottom up.
    static func clearInsets(stage: CGSize, top: CGFloat, bottom: CGFloat,
                            captions: [CGRect]) -> (top: CGFloat, bottom: CGFloat) {
        var upper = top, lower = bottom
        let bounds = CGRect(origin: .zero, size: stage)
        for frame in captions where !frame.isEmpty && frame.intersects(bounds) {
            if frame.midY < stage.height / 2 {
                upper = max(upper, frame.maxY + captionGap - cardTopPadding)
            } else {
                lower = max(lower, stage.height - frame.minY + captionGap - cardBottomPadding)
            }
        }
        return (upper, lower)
    }

    /// How long a Resume that hasn't started playback keeps the card away
    /// (VPStudio Player first reads the saved engine choice). If playback
    /// starts the card is gone anyway; if it didn't, the card comes back.
    static let resumeGrace: Duration = .seconds(3)
}

/// Where the window's captions are drawn, reported by each caption view so
/// the pause screen can sit beneath them and keep its text out of their way.
struct PlayerCaptionFramesKey: PreferenceKey {
    static let defaultValue: [Anchor<CGRect>] = []
    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    /// Reports this caption's drawn bounds (text plate, picture subtitle or second line).
    func reportsPlayerCaptionFrame() -> some View {
        anchorPreference(key: PlayerCaptionFramesKey.self, value: .bounds) { [$0] }
    }

    /// Draws `screen` beneath this whole layer (its captions and controls
    /// stay above the dim), given the frames of the captions it reports.
    func pauseScreenUnderCaptions<Screen: View>(@ViewBuilder _ screen: @escaping ([CGRect]) -> Screen) -> some View {
        backgroundPreferenceValue(PlayerCaptionFramesKey.self) { anchors in
            GeometryReader { proxy in screen(anchors.map { proxy[$0] }) }
        }
    }
}

/// Whether the pause came from the viewer. A call, Siri or another app's
/// audio also stops the engine; those pauses don't earn the card.
struct PlayerPauseIntent: Equatable {
    private(set) var isViewerPause = false

    /// The viewer pressed Pause (dock, remote, keyboard).
    mutating func viewerPaused() { isViewerPause = true }
    /// Playback was asked for again: a later stop is not the viewer's.
    mutating func playbackRequested() { isViewerPause = false }
}

/// The card's reveal and Resume, shared by the view and its tests.
@MainActor @Observable
final class PlayerPauseScreenReveal {
    private(set) var isRevealed = false
    private(set) var isResuming = false
    var isShown: Bool { isRevealed && !isResuming }

    init(revealed: Bool = false) { isRevealed = revealed }

    /// The card waits for the pause to settle and steps aside for controls. While a skip's picture is on its way it stays
    /// as it is, up or not.
    func settle(interacting: Bool, awaitingPicture: Bool = false, delay: Duration = PlayerPauseScreenPolicy.revealDelay,
                animation: Animation? = nil) async {
        guard !interacting else {
            withAnimation(animation) { isRevealed = false }
            return
        }
        guard !awaitingPicture else { return }
        if delay > .zero {
            do { try await Task.sleep(for: delay) } catch { return }
        }
        guard !Task.isCancelled else { return }
        withAnimation(animation) { isRevealed = true }
    }

    /// One Resume per showing: the card goes at once, so a second tap can't
    /// cancel the first while VPStudio Player reads the saved mode.
    func beginResume() -> Bool {
        guard isShown else { return false }
        isResuming = true
        return true
    }

    /// The Resume didn't start playback within the grace: show the card again.
    func resumeDidNotStart() { isResuming = false }
}

/// What the card says. Only what's known: no placeholders.
struct PlayerPauseScreenContent: Equatable {
    let title: String
    let episodeLine: String?
    let facts: [String]
    let synopsis: String?

    init(title: String, coordinate: EpisodePlaybackCoordinate?, episodeTitle: String?,
         details: PlayerMediaDetails?, episode: PlayerEpisodeDetails?,
         elapsed: TimeInterval, duration: TimeInterval, runtimeMinutes: Int? = nil) {
        self.title = title
        episodeLine = Self.episodeLine(coordinate: coordinate, episodeTitle: episodeTitle, seriesTitle: title)
        var facts: [String] = []
        if let year = episode?.airYear ?? details?.year { facts.append(String(year)) }
        let runtime = runtimeMinutes ?? episode?.runtime ?? details?.runtime
        if let remaining = Self.remainingLabel(elapsed: elapsed, duration: duration) {
            if let runtime { facts.append(PlayerMetadataTextPolicy.runtimeLabel(runtime)) }
            facts.append(remaining)
        } else if let runtime {
            facts.append(PlayerMetadataTextPolicy.runtimeLabel(runtime))
        }
        if let rating = details?.rating { facts.append("★ \(MediaRatingPolicy.displayText(rating))") }
        self.facts = facts
        synopsis = episode?.overview ?? details?.overview
    }

    static func episodeLine(coordinate: EpisodePlaybackCoordinate?, episodeTitle: String?, seriesTitle: String) -> String? {
        var name = PlayerDockTitleLine.nameWithoutCode(episodeTitle)
        if name == PlayerEpisodeDisplayPolicy.normalized(seriesTitle) { name = nil }
        let number = coordinate.map { "S\($0.season) · E\($0.episode)" }
        let parts = [number, name].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func remainingLabel(elapsed: TimeInterval, duration: TimeInterval) -> String? {
        guard elapsed.isFinite, duration.isFinite, duration > 0, elapsed >= 0, elapsed < duration else { return nil }
        let minutes = Int(((duration - elapsed) / 60).rounded(.up))
        guard minutes > 0 else { return nil }
        return "\(PlayerMetadataTextPolicy.runtimeLabel(minutes)) left"
    }
}

/// A dim over the paused picture with the title's details above the dock.
/// Only the Resume button takes input: the dock and the picture keep theirs.
struct PlayerPauseScreen: View {
    let content: PlayerPauseScreenContent
    let topInset: CGFloat
    let bottomInset: CGFloat
    /// A menu, scrub or dock adjustment is in progress. The card steps aside
    /// and comes back once the controls are idle again.
    var isInteracting = false
    /// A skip in the paused film waits for its picture.
    var isAwaitingPicture = false
    /// Captions on screen, in this view's coordinates. The card never covers them.
    var captionFrames: [CGRect] = []
    let motionAnimationsEnabled: Bool
    /// Tests: the card's frame in this view's coordinates.
    var onCardFrame: ((CGRect) -> Void)? = nil
    let onResume: () -> Void
    @State private var reveal: PlayerPauseScreenReveal
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    /// `reveal` lets renders and tests drive the same reveal the card runs.
    init(content: PlayerPauseScreenContent, topInset: CGFloat, bottomInset: CGFloat, isInteracting: Bool = false,
         isAwaitingPicture: Bool = false,
         captionFrames: [CGRect] = [], motionAnimationsEnabled: Bool, reveal: PlayerPauseScreenReveal? = nil,
         onCardFrame: ((CGRect) -> Void)? = nil, onResume: @escaping () -> Void) {
        self.content = content
        self.topInset = topInset
        self.bottomInset = bottomInset
        self.isInteracting = isInteracting
        self.isAwaitingPicture = isAwaitingPicture
        self.captionFrames = captionFrames
        self.motionAnimationsEnabled = motionAnimationsEnabled
        self.onCardFrame = onCardFrame
        self.onResume = onResume
        _reveal = State(initialValue: reveal ?? PlayerPauseScreenReveal())
    }

    /// What the card gives up, in order, when the space beside the captions is
    /// short: synopsis lines, then the facts, then the episode line. "Paused",
    /// the title and Resume always stay.
    private enum Detail: Int, CaseIterable {
        case full, synopsisTwo, synopsisOne, noSynopsis, noFacts, minimal
    }

    var body: some View {
        GeometryReader { stage in
            let clear = PlayerPauseScreenPolicy.clearInsets(stage: stage.size, top: topInset, bottom: bottomInset,
                                                            captions: captionFrames)
            screen(top: clear.top, bottom: clear.bottom)
        }
    }

    private func screen(top: CGFloat, bottom: CGFloat) -> some View {
        ZStack(alignment: .bottomLeading) {
            if reduceTransparency {
                Color.black.opacity(PlayerPauseScreenPolicy.reducedTransparencyDim)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else {
                LinearGradient(stops: [
                    .init(color: .black.opacity(0.18), location: 0),
                    .init(color: .black.opacity(0.42), location: 0.45),
                    .init(color: .black.opacity(0.82), location: 1),
                ], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

                // A second, local backing under the text block (see `textScrimStops`).
                LinearGradient(
                    stops: PlayerPauseScreenPolicy.textScrimStops(increasedContrast: systemContrast == .increased)
                        .map { .init(color: .black.opacity($0.opacity), location: $0.location) },
                    startPoint: .leading, endPoint: .trailing
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }

            // The largest text sizes can outgrow a short window: the card
            // scrolls, opening on its Resume button, rather than clip.
            ViewThatFits(in: .vertical) {
                ForEach(Detail.allCases, id: \.self) { detail in
                    paddedCard(detail, top: top, bottom: bottom)
                }
                // "Paused", the title and Resume always stay whole: when they
                // can't fit beside the captions, they take the card's own
                // insets and the captions draw over the dim as before.
                paddedCard(.minimal, top: topInset, bottom: bottomInset)
                ScrollView(.vertical) { card(.minimal).padding(.leading, 44).padding(.trailing, 32)
                    .frame(maxWidth: .infinity, alignment: .bottomLeading) }
                    .scrollBounceBehavior(.basedOnSize)
                    .defaultScrollAnchor(.bottom)
                    .padding(.top, topInset + PlayerPauseScreenPolicy.cardTopPadding)
                    .padding(.bottom, bottomInset + PlayerPauseScreenPolicy.cardBottomPadding)
            }
        }
        .coordinateSpace(.named(Self.space))
        .opacity(reveal.isShown ? 1 : 0)
        .allowsHitTesting(reveal.isShown)
        // An unrevealed card isn't there for VoiceOver either.
        .accessibilityHidden(!reveal.isShown)
        .task(id: [isInteracting, isAwaitingPicture]) {
            await reveal.settle(interacting: isInteracting, awaitingPicture: isAwaitingPicture,
                                animation: motionAnimationsEnabled ? .easeOut(duration: isInteracting ? 0.15 : 0.35) : nil)
        }
        .task(id: reveal.isResuming) {
            guard reveal.isResuming else { return }
            do { try await Task.sleep(for: PlayerPauseScreenPolicy.resumeGrace) } catch { return }
            reveal.resumeDidNotStart()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player.pauseScreen")
    }

    private static let space = "player.pauseScreen.stage"

    private func paddedCard(_ detail: Detail, top: CGFloat, bottom: CGFloat) -> some View {
        card(detail)
            .padding(.leading, 44)
            .padding(.trailing, 32)
            .padding(.top, top + PlayerPauseScreenPolicy.cardTopPadding)
            .padding(.bottom, bottom + PlayerPauseScreenPolicy.cardBottomPadding)
            .frame(maxWidth: .infinity, alignment: .bottomLeading)
    }

    private func card(_ detail: Detail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text("Paused")
            } icon: {
                Circle().fill(VPColor.accent).frame(width: 8, height: 8)
            }
            .font(.caption.weight(.bold))
            .textCase(.uppercase)
            .tracking(2)
            .foregroundStyle(.white.opacity(0.82))
            .allowsHitTesting(false)

            // Scales with Dynamic Type and wraps instead of shrinking.
            Text(content.title)
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
                .shadow(color: .black.opacity(0.5), radius: 12, y: 2)
                .accessibilityAddTraits(.isHeader)
                .allowsHitTesting(false)

            if let episode = content.episodeLine, detail != .minimal {
                Text(episode)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(2)
                    .accessibilityIdentifier("player.pauseScreen.episode")
                    .allowsHitTesting(false)
            }

            if !content.facts.isEmpty, detail.rawValue < Detail.noFacts.rawValue {
                facts.allowsHitTesting(false)
            }

            if let synopsis = content.synopsis, detail.rawValue < Detail.noSynopsis.rawValue {
                Text(synopsis)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.84))
                    .lineLimit(detail == .synopsisOne ? 1 : detail == .synopsisTwo ? 2 : typeSize.isAccessibilitySize ? 5 : 3)
                    .frame(maxWidth: 620, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .allowsHitTesting(false)
            }

            Button {
                guard reveal.beginResume() else { return }
                onResume()
            } label: {
                Label("Resume", systemImage: "play.fill")
                    .font(.headline)
            }
            // The app's standard primary button (journey J32), as the wizard's.
            .buttonStyle(VPButtonStyle(kind: .primary))
            .disabled(reveal.isResuming)
            .padding(.top, 6)
            .accessibilityIdentifier("player.pauseScreen.resume")
        }
        .frame(maxWidth: 680, alignment: .leading)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { onCardFrame?($0) }
    }

    private var facts: some View {
        HStack(spacing: 8) {
            ForEach(content.facts, id: \.self) { fact in
                Text(fact)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 10)
                    .frame(minHeight: 26)
                    .background(.black.opacity(0.32), in: VPPillShape())
                    .overlay(VPPillShape().strokeBorder(.white.opacity(0.18), lineWidth: 1))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(content.facts.joined(separator: ", "))
    }
}
