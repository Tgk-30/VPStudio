#if DEBUG
import Foundation

/// Trace only: which value had the whole player worked out again, counted for the pacing line's five seconds.
///
/// Only SwiftUI knows, and it says so in one place: `_printChanges()`, on the standard output. So that one sentence is
/// caught on its way and counted. Names of properties, never what is in them.
@MainActor
enum PlayerRedrawCauses {
    private static var tally = Tally()
    private static let sink = Sink()

    /// Called from the player's body with its `_printChanges()`.
    static func note(_ sayChanges: () -> Void) {
        guard let sink else { sayChanges(); return }
        tally.add(sink.caught(sayChanges))
    }

    /// nil when nothing was drawn.
    static func takeLine() -> String? { tally.take() }

    /// Plain values, so that a test can read any sentence to it.
    struct Tally {
        private var times: [String: Int] = [:]
        private var redraws = 0

        /// "PlayerView: @self, _playbackState, \VPPlayerEngine.duration changed."
        mutating func add(_ text: String) {
            for line in text.split(separator: "\n") where line.hasPrefix("PlayerView: ") {
                redraws += 1
                var names = line.dropFirst("PlayerView: ".count)
                if names.hasSuffix(".") { names.removeLast() }
                if names.hasSuffix(" changed") { names.removeLast(" changed".count) }
                for name in names.components(separatedBy: ", ") { times[Self.words(name), default: 0] += 1 }
            }
        }

        mutating func take() -> String? {
            defer { self = .init() }
            guard redraws > 0 else { return nil }
            let named = times.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.prefix(10)
            return "main redraws \(redraws): " + named.map { "\($0.key) \($0.value)x" }.joined(separator: ", ")
        }

        /// "_playbackState" is "playback state": the log's cleaner takes a long name for a code and hides it.
        static func words(_ name: String) -> String {
            var words = "", previous: Character = " "
            for letter in name {
                guard letter.isLetter || letter.isNumber else { previous = " "; continue }
                if !words.isEmpty, previous == " " || (letter.isUppercase && !previous.isUppercase) { words.append(" ") }
                words.append(contentsOf: letter.lowercased())
                previous = letter
            }
            return words.isEmpty ? "unknown" : words
        }
    }

    /// The standard output, borrowed for one sentence. What others print meanwhile goes on to where it was going.
    private struct Sink {
        private let from: Int32, to: Int32, console: Int32

        init?() {
            var ends: [Int32] = [0, 0]
            guard pipe(&ends) == 0 else { return nil }
            let console = dup(STDOUT_FILENO)
            // Neither end may ever keep the main thread waiting.
            guard console >= 0, fcntl(ends[0], F_SETFL, O_NONBLOCK) == 0, fcntl(ends[1], F_SETFL, O_NONBLOCK) == 0 else {
                close(ends[0]); close(ends[1])
                if console >= 0 { close(console) }
                return nil
            }
            (from, to, self.console) = (ends[0], ends[1], console)
        }

        func caught(_ work: () -> Void) -> String {
            fflush(stdout)
            guard dup2(to, STDOUT_FILENO) >= 0 else { work(); return "" }
            work()
            fflush(stdout)
            dup2(console, STDOUT_FILENO)
            var bytes = [UInt8](repeating: 0, count: 4096), text = ""
            while true {
                let count = read(from, &bytes, bytes.count)
                guard count > 0 else { break }
                text += String(decoding: bytes[..<count], as: UTF8.self)
            }
            let others = text.split(separator: "\n").filter { !$0.hasPrefix("PlayerView: ") }.joined(separator: "\n")
            if !others.isEmpty { print(others) }
            return text
        }
    }
}
#endif
