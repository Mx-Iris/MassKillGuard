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
    private let files: [URL]
    private let isNeeded: @Sendable () -> Bool
    private let currentStatus: @Sendable () -> GuardStatus
    private let onChange: @Sendable (GuardStatus) -> Void

    /// `nil` while nobody listens.
    private var lastStatus: GuardStatus?
    /// The one of the last status. Never goes back.
    private var revision = 0
    private var watchers: [FileWatcher] = []
    private var timer: (any DispatchSourceTimer)?

    /// - Parameters:
    ///   - files: The files that the status depends on, and their directories.
    ///   - isNeeded: Whether anybody listens.
    ///   - currentStatus: Returns the status. Its revision does not matter.
    ///   - onChange: Called on a queue of the monitor, and only with a status
    ///     that is different from the one before. It must not wait for anything.
    init(
        files: [URL], isNeeded: @escaping @Sendable () -> Bool, currentStatus: @escaping @Sendable () -> GuardStatus,
        onChange: @escaping @Sendable (GuardStatus) -> Void
    ) {
        self.files = files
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

    /// Calls `body` with the status before this returns.
    ///
    /// It takes turns with `onChange`, so whatever comes later is newer. The
    /// caller waits for its turn on purpose: an app that asks again and again
    /// only holds up itself.
    ///
    /// - Parameter body: Must not wait for anything, nor call the monitor.
    func withCurrentStatus(_ body: (GuardStatus) -> Void) {
        queue.sync { body(refresh()) }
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
        revision += 1
        var status = currentStatus()
        status.revision = revision
        lastStatus = status
        watchers = files.map { file in
            FileWatcher(url: file, queue: queue) { [weak self] in self?.refresh() }
        }
        scheduleRefresh(for: status)
    }

    /// Looks at everything again, and tells when something is different.
    @discardableResult
    private func refresh() -> GuardStatus {
        watchers.forEach { $0.follow() }
        var status = currentStatus()
        status.revision = revision
        // An app can ask just when it goes away.
        guard let lastStatus else {
            return status
        }
        if status != lastStatus {
            revision += 1
            status.revision = revision
            self.lastStatus = status
            onChange(status)
        }
        scheduleRefresh(for: status)
        return status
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
