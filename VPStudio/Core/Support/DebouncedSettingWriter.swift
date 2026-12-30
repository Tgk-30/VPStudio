import Foundation

/// Debounced, per-key setting saves for settings screens.
///
/// - Typing schedules a save per key; a newer value for the same key replaces
///   the pending one, and writes for one key always land in order (a newer
///   write waits for the older one), so an earlier value can never win.
/// - `flush()` (leaving the screen) writes every pending key now with its latest
///   value, and only pending keys.
/// - Cancellation is never reported; real save errors go to `onError`.
/// - While `isSuspended` is true (Reset All Data) nothing is written.
@MainActor
final class DebouncedSettingWriter {
    typealias Persist = @MainActor (_ key: String, _ value: String) async throws -> Void

    private let delay: Duration
    private let persist: Persist
    private let onError: @MainActor (Error) -> Void
    private let isSuspended: @MainActor () -> Bool
    private var pending: [String: String] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]
    /// Every write still running, including ones a newer value superseded.
    private var running: [Task<Void, Never>] = []

    init(delay: Duration, isSuspended: @escaping @MainActor () -> Bool = { false },
         onError: @escaping @MainActor (Error) -> Void, persist: @escaping Persist) {
        self.delay = delay
        self.persist = persist
        self.onError = onError
        self.isSuspended = isSuspended
    }

    /// Keys with a value typed but not yet written.
    var pendingKeys: Set<String> { Set(pending.keys) }

    func schedule(_ key: String, _ value: String) {
        pending[key] = value
        let previous = tasks[key]
        previous?.cancel()
        let task = Task { [weak self] in
            let waited = (try? await Task.sleep(for: self?.delay ?? .zero)) != nil
            // Even when superseded, stay in the key's chain until the earlier
            // write finishes, so anything chained after this one also waits.
            await previous?.value
            guard waited, let self, !Task.isCancelled, self.pending[key] == value else { return }
            await self.write(key, value)
        }
        tasks[key] = task
        running.append(task)
    }

    /// Writes every pending key now with its latest value.
    func flush() {
        let values = pending
        let previous = tasks
        for task in previous.values { task.cancel() }
        tasks.removeAll()
        guard !isSuspended() else { pending.removeAll(); return }
        for (key, value) in values {
            let earlier = previous[key]
            let task = Task { [weak self] in
                await earlier?.value
                guard let self, self.pending[key] == value else { return }
                await self.write(key, value)
            }
            tasks[key] = task
            running.append(task)
        }
    }

    /// Forgets what is waiting for this key. A write that has begun goes on.
    func drop(_ key: String) { pending[key] = nil }

    /// Drops everything pending without writing (data reset).
    func cancelAll() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        pending.removeAll()
    }

    /// Waits until every scheduled or flushed write has finished.
    func waitUntilIdle() async {
        while !running.isEmpty {
            let current = running
            for task in current { await task.value }
            running.removeAll { task in current.contains(task) }
        }
        tasks.removeAll()
    }

    private func write(_ key: String, _ value: String) async {
        guard !isSuspended() else { return }
        do {
            try await persist(key, value)
            if pending[key] == value { pending[key] = nil }
        } catch is CancellationError {
            return
        } catch {
            onError(error)
        }
    }
}

/// Runs the latest request only: a new one cancels the previous, and a result
/// from a superseded run is never applied.
@MainActor
final class LatestOnlyTask {
    private var task: Task<Void, Never>?
    private var generation: UInt64 = 0

    func run<Value: Sendable>(_ work: @escaping @Sendable () async -> Value?, apply: @escaping @MainActor (Value) -> Void) {
        task?.cancel()
        generation &+= 1
        let mine = generation
        task = Task { [weak self] in
            let value = await work()
            guard let self, !Task.isCancelled, self.generation == mine, let value else { return }
            apply(value)
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        generation &+= 1
    }

    func waitUntilIdle() async { await task?.value }
}

/// One running job at a time: starting a new one cancels the previous, whose
/// cancellation checks then skip applying stale results. Leaving a screen
/// calls `cancel()`.
@MainActor
final class SupersedingTask {
    private var task: Task<Void, Never>?

    func start(_ work: @escaping @MainActor () async -> Void) {
        task?.cancel()
        task = Task { await work() }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    func waitUntilIdle() async { await task?.value }
}

/// What a settings page has read, or handed over to be saved, by key.
@MainActor
final class SavedSettingValues {
    private var values: [String: AnyHashable] = [:]
    private var read: Set<String> = []
    private var latest = 0

    func beginReload() -> Int {
        latest += 1
        return latest
    }

    func isLatest(_ reload: Int) -> Bool { reload == latest }

    /// Read before, or chosen by the viewer.
    func knows(_ key: String) -> Bool { values[key] != nil }

    /// The value to show: the one read, or what is shown already if it could not be read.
    func take<Value: Hashable>(_ read: Value?, _ key: String, shown: Value) -> Value {
        guard let read else { return shown }
        values[key] = read
        self.read.insert(key)
        return read
    }

    /// Only the viewer's own change is saved. A value that was read is known here before it is shown.
    func isViewersChange<Value: Hashable>(_ value: Value, _ key: String) -> Bool {
        guard values[key] != AnyHashable(value) else { return false }
        values[key] = value
        return true
    }

    /// The page empties a field by itself. That is not the viewer's change, and the saved text counts as unread again.
    func emptied(_ key: String) {
        values[key] = ""
        read.remove(key)
    }

    /// A field that was never read is empty without its saved text being gone, so emptying it again deletes nothing.
    func schedule(_ value: String, _ key: String, with writer: DebouncedSettingWriter) {
        if value.isEmpty, !read.contains(key) { writer.drop(key) } else { writer.schedule(key, value) }
    }
}
