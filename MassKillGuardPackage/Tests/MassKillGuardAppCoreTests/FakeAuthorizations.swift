import Foundation
import MassKillGuardAppCore
import MassKillGuardInterface
import os

/// Makes authorizations that stand for nobody, and knows which of them still exist.
@MainActor
final class FakeAuthorizations {
    private final class Authorization: RequestAuthorization {
        let externalForm: Data
        private let count: OSAllocatedUnfairLock<Int>

        init(number: UInt8, count: OSAllocatedUnfairLock<Int>) {
            externalForm = Data([number])
            self.count = count
            count.withLock { $0 += 1 }
        }

        deinit {
            count.withLock { $0 -= 1 }
        }
    }

    /// Thrown instead of making one.
    var failure: GuardServiceError?
    private var lastNumber: UInt8 = 0
    private let count = OSAllocatedUnfairLock(initialState: 0)

    /// How many of them exist.
    var livingCount: Int {
        count.withLock { $0 }
    }

    /// Makes one. The first says 1, the second 2.
    func make() throws(GuardServiceError) -> any RequestAuthorization {
        if let failure {
            throw failure
        }
        lastNumber += 1
        return Authorization(number: lastNumber, count: count)
    }
}
