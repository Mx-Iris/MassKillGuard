import os

/// Remembers what happened on whatever thread.
package final class Recorder<Value: Sendable>: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: [Value]())

    package init() {}

    package var values: [Value] {
        state.withLock { $0 }
    }

    package func add(_ value: Value) {
        state.withLock { $0.append(value) }
    }

    /// Returns everything and forgets it.
    package func removeAll() -> [Value] {
        state.withLock { values in
            defer { values = [] }
            return values
        }
    }
}

/// Waits until something is true that somebody else sees to.
package func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0 ..< 1000 {
        if condition() {
            return true
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}
