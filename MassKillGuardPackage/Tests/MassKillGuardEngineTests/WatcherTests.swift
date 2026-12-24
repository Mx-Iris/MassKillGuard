import Darwin
import Dispatch
import Foundation
@testable import MassKillGuardEngine
import MassKillGuardInterface
import os
import Testing
import TestingSupport

/// Writes into a file without replacing it, as `tee` does.
func writeInPlace(_ text: String, to url: URL) throws {
    let file = try FileHandle(forWritingTo: url)
    defer { try? file.close() }
    try file.truncate(atOffset: 0)
    try file.write(contentsOf: Data(text.utf8))
}

@Suite("Watching files")
struct FileWatcherTests {
    private let queue = DispatchQueue(label: "FileWatcherTests")
    private let changes = Recorder<Bool>()
    private let directory: TemporaryDirectory

    init() throws {
        directory = try TemporaryDirectory()
    }

    /// Waits until the watcher tells of something that was not there before.
    private func noticesChange(_ change: () throws -> Void) async throws -> Bool {
        // What is on its way still belongs to the change before.
        try await Task.sleep(for: .milliseconds(200))
        let count = changes.values.count
        try change()
        return await eventually { changes.values.count > count }
    }

    @Test("a file is watched when it is written in place, replaced, removed, and made again")
    func file() async throws {
        let url = directory.paths.configuration
        try url.write(Data("1".utf8))
        let watcher = queue.sync {
            FileWatcher(url: url, queue: queue) { [changes] in changes.add(true) }
        }
        defer { queue.sync { watcher.cancel() } }
        #expect(await eventually { !changes.values.isEmpty })
        #expect(try await noticesChange { try writeInPlace("2", to: url) })
        #expect(try await noticesChange { try url.write(Data("3".utf8)) })
        #expect(try await noticesChange { try writeInPlace("4", to: url) })
        #expect(try await noticesChange { try FileManager.default.removeItem(at: url) })
        #expect(try await noticesChange { try url.write(Data("5".utf8)) })
        #expect(try await noticesChange { try writeInPlace("6", to: url) })
    }

    @Test("when a file cannot be opened it is tried again until it works")
    func retry() async throws {
        let url = directory.paths.configuration
        try url.write(Data("1".utf8))
        let attempts = Recorder<String>()
        let watcher = queue.sync {
            FileWatcher(url: url, queue: queue, retryDelay: 0.05, openPath: { path in
                attempts.add(path)
                guard attempts.values.count > 2 else {
                    errno = EMFILE
                    return -1
                }
                return open(path, O_EVTONLY)
            }, onChange: { [changes] in changes.add(true) })
        }
        defer { queue.sync { watcher.cancel() } }
        // It looks once more when it begins, for what has changed until then.
        #expect(await eventually { !changes.values.isEmpty })
        #expect(attempts.values == [url.path, url.path, url.path])
        #expect(try await noticesChange { try writeInPlace("2", to: url) })
    }

    @Test("a watcher that is cancelled does not try again")
    func cancellation() async throws {
        let attempts = Recorder<String>()
        let watcher = queue.sync {
            FileWatcher(url: directory.paths.configuration, queue: queue, retryDelay: 0.2, openPath: { path in
                attempts.add(path)
                errno = EMFILE
                return -1
            }, onChange: {})
        }
        queue.sync { watcher.cancel() }
        try await Task.sleep(for: .seconds(1))
        #expect(attempts.values.count == 1)
    }
}

@Suite("Watching the status")
struct StatusMonitorTests {
    @Test("what is told later is never older, whether somebody asks or not")
    func order() {
        let clock = OSAllocatedUnfairLock(initialState: 0)
        let told = Recorder<GuardStatus>()
        // It is different every time somebody looks.
        let monitor = StatusMonitor(
            files: [], isNeeded: { true },
            currentStatus: {
                let time = clock.withLock { time in
                    time += 1
                    return time
                }
                return GuardStatus(build: "\(time)", startDate: Date(timeIntervalSince1970: 0), configuration: GuardConfiguration())
            },
            onChange: { told.add($0) }
        )
        monitor.listenerWasAdded()
        DispatchQueue.concurrentPerform(iterations: 200) { _ in
            monitor.withCurrentStatus { told.add($0) }
        }
        let statuses = told.values
        // Whoever asks makes everybody hear about the change too.
        #expect(statuses.count == 400)
        let times = statuses.compactMap { Int($0.build) }
        #expect(times == times.sorted())
        #expect(statuses.map(\.revision) == statuses.map(\.revision).sorted())
        #expect(Set(statuses.map(\.revision)).count == 200)
    }

    @Test("the revision stays the same while nothing changes")
    func sameRevision() {
        let monitor = StatusMonitor(
            files: [], isNeeded: { true },
            currentStatus: { GuardStatus(build: "", startDate: Date(timeIntervalSince1970: 0), configuration: GuardConfiguration()) },
            onChange: { _ in Issue.record("nothing has changed") }
        )
        monitor.listenerWasAdded()
        let told = Recorder<Int>()
        for _ in 0 ..< 3 {
            monitor.withCurrentStatus { told.add($0.revision) }
        }
        #expect(told.values.count == 3)
        #expect(Set(told.values).count == 1)
    }
}
