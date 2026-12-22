// SPDX-License-Identifier: Apache-2.0
import EditRunKit
import os
import OuroborosCore

/// One compile or link at a time in this process: the in-process frontend and lld share global state. `ReloadBuilder`
/// holds it for a whole edit, and the SDK installer holds it to delete an SDK, so no build starts halfway through.
/// Never queues. One per process, because the toolchain it guards is one per process.
public final class CompilerLock: BuildLock, @unchecked Sendable {
    public static let shared = CompilerLock()

    private let held = OSAllocatedUnfairLock(initialState: false)
    private let changeHandler = OSAllocatedUnfairLock<(@Sendable (_ held: Bool) -> Void)?>(initialState: nil)

    init() {}

    /// Runs `handler` each time the lock is taken (true) or let go (false): the SDK screen turns Delete off meanwhile.
    public func onChange(_ handler: @escaping @Sendable (_ held: Bool) -> Void) { changeHandler.withLock { $0 = handler } }

    public var isHeld: Bool { held.withLock { $0 } }

    /// The SDK installer's view of the lock.
    public var gate: ToolchainGate {
        ToolchainGate(isBusy: { [self] in isHeld }, runExclusive: { [self] body in withLock(body) != nil })
    }

    public func tryAcquire() -> Bool {
        let acquired = held.withLock { isHeld -> Bool in
            if isHeld { return false }
            isHeld = true
            return true
        }
        if acquired { changeHandler.withLock { $0 }?(true) }
        return acquired
    }

    public func release() {
        held.withLock { $0 = false }
        changeHandler.withLock { $0 }?(false)
    }

    /// Runs `body` holding the lock; nil, without running it, when someone else holds it.
    public func withLock<T>(_ body: () -> T) -> T? {
        guard tryAcquire() else { return nil }
        defer { release() }
        return body()
    }
}
