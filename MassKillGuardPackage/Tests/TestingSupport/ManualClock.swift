import Foundation
import os

/// A clock that only goes on when a test says so.
package final class ManualClock: Clock, Sendable {
    package struct Instant: InstantProtocol {
        fileprivate var time: Duration

        package func advanced(by duration: Duration) -> Instant {
            Instant(time: time + duration)
        }

        package func duration(to other: Instant) -> Duration {
            other.time - time
        }

        package static func < (left: Instant, right: Instant) -> Bool {
            left.time < right.time
        }
    }

    private struct State {
        var now = Instant(time: .zero)
        var sleepers: [UUID: (deadline: Instant, continuation: CheckedContinuation<Void, any Error>)] = [:]
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    package init() {}

    package var now: Instant {
        state.withLock { $0.now }
    }

    /// How far it was moved on.
    package var elapsedTime: Duration {
        now.time
    }

    package var minimumResolution: Duration {
        .zero
    }

    /// How long everybody who sleeps still has to, the shortest time first.
    package var remainingTimes: [Duration] {
        state.withLock { state in state.sleepers.values.map { state.now.duration(to: $0.deadline) }.sorted() }
    }

    package func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let identifier = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let result: Result<Void, any Error>? = state.withLockUnchecked { state in
                    if Task.isCancelled {
                        return .failure(CancellationError())
                    }
                    if deadline <= state.now {
                        return .success(())
                    }
                    state.sleepers[identifier] = (deadline, continuation)
                    return nil
                }
                if let result {
                    continuation.resume(with: result)
                }
            }
        } onCancel: {
            let sleeper = state.withLockUnchecked { $0.sleepers.removeValue(forKey: identifier) }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Lets time pass and wakes whoever has slept long enough.
    package func advance(by duration: Duration) {
        let due = state.withLockUnchecked { state in
            state.now = state.now.advanced(by: duration)
            let due = state.sleepers.filter { $0.value.deadline <= state.now }
            due.keys.forEach { state.sleepers[$0] = nil }
            return due.values.sorted { $0.deadline < $1.deadline }
        }
        due.forEach { $0.continuation.resume() }
    }

    /// Waits until somebody sleeps for exactly this long, and lets that time pass.
    ///
    /// - Returns: Whether somebody did.
    package func finishSleep(of duration: Duration) async -> Bool {
        guard await eventually({ remainingTimes.contains(duration) }) else {
            return false
        }
        advance(by: duration)
        return true
    }
}
