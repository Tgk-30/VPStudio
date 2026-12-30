import Foundation
import Testing

@Suite("Ready Finder return to playback")
struct PlayerReadyFinderPresentationTests {
    @Test func aSuccessfulChoiceReturnsToPlaybackInsteadOfLeavingViewingOverIt() throws {
        let source = try finderSource()
        let destination = try region(in: source, from: ".keptDestination(isPresented: $isFindingSources)",
                                     to: ".toolbar")
        #expect(destination.contains("onDone: returnFromReadySourceFinder"))
        let exit = try region(in: source, from: "private func returnFromReadySourceFinder()", to: "private func selectSource")
        #expect(exit.contains("isFindingSources = false"))
        #expect(exit.contains("onClose?()"))
        let resolution = try region(in: source, from: "private func openSource(", to: "struct PlayerReadySourceFinderHeading")
        let accepted = try region(in: resolution, from: "try await access.accept(", to: "} catch is CancellationError")
        #expect(accepted.contains("onDone()"))
        let failures = try region(in: resolution, from: "} catch is CancellationError", to: "case .superseded:")
        #expect(!failures.contains("onDone()"))
    }

    @Test func doneStopsThePendingCheckBeforeReturningWithoutChoosing() throws {
        let source = try finderSource()
        let page = try region(in: source, from: "private struct PlayerReadySourceFinderPage:",
                              to: "struct PlayerReadySourceFinderHeading")
        #expect(page.contains(#"Button("Done", action: closeWithoutChoosing)"#))
        let exit = try region(in: page, from: "private func closeWithoutChoosing()", to: "private func openSource")
        let cancel = try #require(exit.range(of: "cancelSelection()"))
        let close = try #require(exit.range(of: "onDone()"))
        #expect(cancel.lowerBound < close.lowerBound)
        #expect(!exit.contains("access.accept"))
    }

    @Test func finishBoundaryIsCapturedBeforeResolvingAndCheckedUntilEveryCommit() throws {
        let finder = try finderSource()
        let open = try region(in: finder, from: "private func openSource(", to: "struct PlayerReadySourceFinderHeading")
        let snapshot = try #require(open.range(of: "let playback = access.currentPlayback()"))
        let position = try #require(open.range(of: "let position = playback?.expandedPosition"))
        let resolve = try #require(open.range(of: "await access.target.resolve"))
        let accept = try #require(open.range(of: "try await access.accept(.init(release: row, stream: stream), confirmedRoute, completion, position, ownsCheckedChoice)"))
        #expect(snapshot.lowerBound < position.lowerBound && position.lowerBound < resolve.lowerBound && resolve.lowerBound < accept.lowerBound)
        #expect(finder.contains("windowedSelection.begin(row, context: context, completion: captureCompletion())"))

        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
                                encoding: .utf8)
        let windowed = try region(in: player, from: "private func acceptWindowedSource", to: "private func readConfirmedSourceMode")
        let deferredCommit = try region(in: windowed, from: "@MainActor func useSource()", to: "switchToStream(live,")
        #expect(deferredCommit.contains("request.completion.change(comparedTo: sourceCompletionBoundary)"))
        #expect(windowed.contains("startsFromBeginning: request.completion.wasFinished"))
        for (start, end) in [("private func acceptInSessionReadySource", "private var windowedSourceContext"),
                             ("private func selectExpandedSource", "private func prepareExpandedCandidate"),
                             ("private func requestPlayerSourceSelection", "private func checkDownloadedSourcePosition")] {
            let choice = try region(in: player, from: start, to: end)
            #expect(choice.contains("completion.change(comparedTo: sourceCompletionBoundary)"))
            #expect(choice.contains("startsFromBeginning: completion.wasFinished"))
        }
        let request = try region(in: player, from: "private func requestExpandedSource", to: "private func selectExpandedSource")
        #expect(request.contains("let completion = sourceCompletionBoundary"))
        #expect(request.contains("requestID: id, completion: completion"))
        #expect(player.contains(".init(wasFinished: engine.hasPlaybackEnded, revision: engine.playbackCompletionRevision)"))
        let switchSource = try region(in: player, from: "private func switchToStream", to: "private func handlePlaybackProgressForAutoplay")
        #expect(switchSource.contains("let handoff = startsFromBeginning ? nil : sourceSwitchHandoff"))
        #expect(switchSource.contains("PlayerPlaybackRecoveryContext(streamID: plan.stream.id, resumeTarget: 0,"))
        #expect(switchSource.contains("startsFromBeginning: true"))
        #expect(switchSource.contains("startPlaybackPreparation(for: plan.stream, recoveryContext: restart"))
        #expect(player.contains("resumeTarget = recoveryContext.startsFromBeginning ? nil : recoveryContext.resumeTarget"))
    }

    @Test func renderedReadyRowIsRecheckedThroughTheFinalSourceAcceptance() throws {
        var path = root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerSourceChoiceList.swift")
        #if VPSTUDIO_READY_ROW_OWNERSHIP_BASELINE
        if let baseline = ProcessInfo.processInfo.environment["VPSTUDIO_READY_ROW_BASELINE_SOURCE"] {
            path = URL(fileURLWithPath: baseline)
        }
        #endif
        let source = try String(contentsOf: path, encoding: .utf8)
        #expect(source.contains("openSource(source)"))
        #expect(source.contains("retry = { openSource(openingRow) }"))
        let open = try region(in: source, from: "private func openSource(", to: "struct PlayerReadySourceFinderHeading")
        #expect(open.contains("currentReadySelection(presented, in: model)"))
        #expect(open.contains("guard ownsCheckedChoice() else { showChangedSelection(); return }"))
        #expect(open.contains("confirmedRoute, completion, position, ownsCheckedChoice)"))
        #expect(open.contains("error = PlayerSourceChoicePolicy.CheckedDestinationChanged.message"))
    }

    private func finderSource() throws -> String {
        return try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerSourceChoiceList.swift"),
                          encoding: .utf8)
    }

    private var root: URL {
        TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    private func region(in source: String, from start: String, to end: String) throws -> String {
        let first = try #require(source.range(of: start))
        let last = try #require(source.range(of: end, range: first.upperBound..<source.endIndex))
        return String(source[first.lowerBound..<last.lowerBound])
    }
}
