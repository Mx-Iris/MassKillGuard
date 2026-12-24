import Dispatch
import Foundation
import MassKillGuardInterface

/// Notices when the status changes, whoever has changed it.
///
/// The command line writes the files without telling anybody, and a pause or a
/// permission ends by itself. All this only happens while somebody listens.
///
/// The variables are only used on the queue.
final class StatusMonitor: @unchecked Sendable {
    private let queue = DispatchQueue(label: "MassKillGuard.status")
    private let directories: [URL]
    private let isNeeded: @Sendable () -> Bool
    private let currentStatus: @Sendable () -> GuardStatus
    private let onChange: @Sendable (GuardStatus) -> Void

    /// `nil` while nobody listens.
    private var lastStatus: GuardStatus?
    private var watchers: [DirectoryWatcher] = []
    private var timer: (any DispatchSourceTimer)?

    /// - Parameters:
    ///   - directories: Where the files are that the status depends on.
    ///   - isNeeded: Whether anybody listens.
    ///   - onChange: Called on a queue of the monitor, and only with a status
    ///     that is different from the one before.
    init(
        directories: [URL], isNeeded: @escaping @Sendable () -> Bool, currentStatus: @escaping @Sendable () -> GuardStatus,
        onChange: @escaping @Sendable (GuardStatus) -> Void
    ) {
        self.directories = directories
        self.isNeeded = isNeeded
        self.currentStatus = currentStatus
        self.onChange = onChange
    }

    /// Call this when somebody begins to listen. No change from then on is
    /// missed.
    func listenerWasAdded() {
        queue.sync { reconsider() }
    }

    /// Call this when somebody does not listen any more.
    func listenerWasRemoved() {
        queue.async { self.reconsider() }
    }

    private func reconsider() {
        guard isNeeded() else {
            watchers.forEach { $0.cancel() }
            watchers = []
            timer?.cancel()
            timer = nil
            lastStatus = nil
            return
        }
        guard lastStatus == nil else {
            return
        }
        let status = currentStatus()
        lastStatus = status
        watchers = directories.map { directory in
            DirectoryWatcher(directory: directory, queue: queue) { [weak self] in self?.refresh() }
        }
        scheduleRefresh(for: status)
    }

    private func refresh() {
        guard lastStatus != nil else {
            return
        }
        let status = currentStatus()
        scheduleRefresh(for: status)
        if status != lastStatus {
            lastStatus = status
            onChange(status)
        }
    }

    /// Looks again when the next thing runs out.
    private func scheduleRefresh(for status: GuardStatus) {
        timer?.cancel()
        timer = nil
        guard let end = [status.pausedUntil, status.nextKillAllowedUntil].compactMap(\.self).min() else {
            return
        }
        // A little later, so that it is over by then. By the clock on the wall,
        // because these times go on while the Mac sleeps.
        let delay = min(max(end.timeIntervalSinceNow, 0) + 0.05, 86400)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.refresh() }
        timer.schedule(wallDeadline: .now() + delay)
        self.timer = timer
        timer.activate()
    }
}
